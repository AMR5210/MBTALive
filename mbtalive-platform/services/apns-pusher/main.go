// Command apns-pusher is the platform's single hop to Apple Push Notification
// service. It runs two push paths, split by payload type:
//
//   - Notification delivery: consume per-user notifications from
//     mbta-notifications (commute-notifier / llm-gateway), resolve the
//     recipient's device tokens from the compacted mbta-device-tokens topic,
//     and send an APNs alert to each.
//   - Live Activity updates: accept ActivityKit push tokens over HTTP, consume
//     mbta-raw-predictions, and push fresh ContentState to APNs so the
//     lock-screen countdown stays live.
//
// Both share one process, one config, and one APNs cert path. With no APNs
// auth key configured (APNS_KEY_PATH unset) both paths run in DRY-RUN mode -
// they build the exact APNs request and log it instead of sending - so the
// service is fully runnable without the paid Apple Developer key.
package main

import (
	"context"
	"encoding/json"
	"fmt"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	kafka "github.com/segmentio/kafka-go"
	"go.opentelemetry.io/otel"

	"mbtalive-platform/apns-pusher/internal/apns"
	"mbtalive-platform/apns-pusher/internal/config"
	"mbtalive-platform/apns-pusher/internal/kafkaio"
	"mbtalive-platform/apns-pusher/internal/telemetry"
	"mbtalive-platform/apns-pusher/internal/tokenstore"
	"mbtalive-platform/apns-pusher/internal/wire"

	laapns "mbtalive-platform/apns-pusher/internal/liveactivity/apns"
	lahttpapi "mbtalive-platform/apns-pusher/internal/liveactivity/httpapi"
	lakafka "mbtalive-platform/apns-pusher/internal/liveactivity/kafkaio"
	"mbtalive-platform/apns-pusher/internal/liveactivity/registry"
	lawire "mbtalive-platform/apns-pusher/internal/liveactivity/wire"
)

func main() {
	logger := slog.New(slog.NewJSONHandler(os.Stdout, nil))
	cfg := config.Load()

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()

	shutdownTelemetry, err := telemetry.Setup(ctx, "mbtalive-apns-pusher", cfg.OTLPEndpoint)
	if err != nil {
		logger.Error("failed to set up telemetry", "err", err)
		os.Exit(1)
	}
	defer func() {
		shutdownCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_ = shutdownTelemetry(shutdownCtx)
	}()

	apnsCfg := apns.Config{
		KeyPath:  cfg.APNSKeyPath,
		KeyID:    cfg.APNSKeyID,
		TeamID:   cfg.APNSTeamID,
		BundleID: cfg.APNSBundleID,
		Host:     cfg.APNSHost,
	}
	alertClient, err := apns.New(apnsCfg, logger)
	if err != nil {
		logger.Error("failed to set up APNs alert client", "err", err)
		os.Exit(1)
	}
	liveClient, err := laapns.New(laapns.Config{
		KeyPath:  cfg.APNSKeyPath,
		KeyID:    cfg.APNSKeyID,
		TeamID:   cfg.APNSTeamID,
		BundleID: cfg.APNSBundleID,
		Host:     cfg.APNSHost,
	}, logger)
	if err != nil {
		logger.Error("failed to set up APNs Live Activity client", "err", err)
		os.Exit(1)
	}

	// Notification delivery.
	store := tokenstore.New()
	go runTokenHydrator(ctx, cfg, store, logger)
	go runNotificationConsumer(ctx, cfg, store, alertClient, logger)

	// Live Activity updates. Buffered depth 1 coalesces bursts of prediction
	// messages into at most one pending push cycle.
	reg := registry.New()
	pushSignal := make(chan struct{}, 1)
	go runPredictionConsumer(ctx, cfg, reg, logger, pushSignal)
	go runPusher(ctx, cfg, reg, liveClient, logger, pushSignal)

	// One HTTP server: the Live Activity registration API + a shared health check.
	go runHTTP(ctx, cfg, reg, logger)

	<-ctx.Done()
	logger.Info("shutting down")
	// Brief grace so any in-flight APNs push completes before the process exits.
	time.Sleep(time.Second)
}

// --- Notification delivery --------------------------------------------------

// runTokenHydrator materializes the user -> device-token map from the compacted
// mbta-device-tokens topic. A unique group id per process replays the whole log
// on every start.
func runTokenHydrator(ctx context.Context, cfg config.Config, store *tokenstore.Store, logger *slog.Logger) {
	host, _ := os.Hostname()
	group := fmt.Sprintf("apns-pusher-tokens-%s-%d", host, time.Now().UnixNano())
	reader := kafkaio.NewHydratorReader(cfg.KafkaBrokers(), cfg.KafkaTopicDeviceTokens, group)
	defer reader.Close()

	logger.Info("hydrating device tokens", "topic", cfg.KafkaTopicDeviceTokens, "group", group)
	for ctx.Err() == nil {
		msg, err := reader.FetchMessage(ctx)
		if err != nil {
			if ctx.Err() != nil {
				return
			}
			logger.Error("device-token fetch error", "err", err)
			continue
		}
		token, entry, ok := wire.ParseDeviceToken(msg.Key, msg.Value)
		if ok {
			if entry == nil {
				store.Delete(token)
			} else {
				store.Upsert(tokenstore.Entry{
					UserID:      entry.UserID,
					DeviceToken: entry.DeviceToken,
					BundleID:    entry.BundleID,
					Environment: entry.Environment,
				})
			}
		}
		// No commit: the unique group replays from the beginning each restart.
	}
}

// runNotificationConsumer delivers each per-user notification to that user's
// registered devices.
func runNotificationConsumer(ctx context.Context, cfg config.Config, store *tokenstore.Store, alertClient *apns.Client, logger *slog.Logger) {
	reader := kafkaio.NewReader(cfg.KafkaBrokers(), cfg.KafkaTopicNotifications, cfg.NotificationsConsumerGroup)
	defer reader.Close()

	logger.Info("consuming notifications", "topic", cfg.KafkaTopicNotifications, "group", cfg.NotificationsConsumerGroup, "dry_run", alertClient.DryRun())
	for ctx.Err() == nil {
		msg, err := reader.FetchMessage(ctx)
		if err != nil {
			if ctx.Err() != nil {
				return
			}
			logger.Error("notification fetch error", "err", err)
			continue
		}
		handleNotification(ctx, msg.Headers, msg.Value, store, alertClient, logger)
		if err := reader.CommitMessages(ctx, msg); err != nil {
			logger.Error("commit error", "err", err)
		}
	}
}

func handleNotification(ctx context.Context, headers []kafka.Header, value []byte, store *tokenstore.Store, alertClient *apns.Client, logger *slog.Logger) {
	msgCtx := otel.GetTextMapPropagator().Extract(ctx, telemetry.KafkaHeaderCarrier{Headers: headers})

	n, ok := wire.ParseNotification(value)
	if !ok {
		// System-wide (no user_id) or malformed - not this path's job.
		return
	}

	entries := store.TokensFor(n.UserID)
	if len(entries) == 0 {
		logger.Info("no device tokens for user - dropping", "user", n.UserID, "kind", n.Kind)
		return
	}

	alert := apns.Alert{Title: titleFor(n.Kind), Body: n.Text}
	for _, e := range entries {
		if err := alertClient.PushAlert(msgCtx, e.DeviceToken, n.UserID, n.RouteID, alert); err != nil {
			logger.Error("push failed", "user", n.UserID, "device", e.DeviceToken, "err", err)
		}
	}
}

// titleFor maps a notification kind to a user-facing title. (Body carries the
// LLM-written sentence; iOS shows the app name above the title.)
func titleFor(kind string) string {
	switch kind {
	case "commute_impact":
		return "Commute alert"
	case "alert_summary":
		return "Service alert"
	case "delay_prediction":
		return "Delay heads-up"
	default:
		return "MBTALive"
	}
}

// --- Live Activity updates --------------------------------------------------

// runPredictionConsumer folds prediction envelopes into the registry and nudges
// the pusher after each one.
func runPredictionConsumer(ctx context.Context, cfg config.Config, reg *registry.Registry, logger *slog.Logger, pushSignal chan<- struct{}) {
	reader := lakafka.NewReader(cfg.KafkaBrokers(), cfg.KafkaTopicPredictions, cfg.PredictionsConsumerGroup)
	defer reader.Close()

	logger.Info("consuming predictions", "topic", cfg.KafkaTopicPredictions, "group", cfg.PredictionsConsumerGroup)
	for ctx.Err() == nil {
		msg, err := reader.FetchMessage(ctx)
		if err != nil {
			if ctx.Err() != nil {
				return
			}
			logger.Error("kafka fetch failed", "err", err)
			continue
		}

		var env lawire.Envelope
		if err := json.Unmarshal(msg.Value, &env); err != nil {
			logger.Error("failed to decode envelope", "err", err)
			_ = reader.CommitMessages(ctx, msg)
			continue
		}
		reg.Apply(env)

		// Non-blocking nudge: if a push cycle is already queued, drop this one.
		select {
		case pushSignal <- struct{}{}:
		default:
		}

		if err := reader.CommitMessages(ctx, msg); err != nil {
			logger.Error("failed to commit offset", "err", err)
		}
	}
}

// runPusher pushes updated ContentState to APNs on prediction changes and on a
// heartbeat, deduping on the arrivals signature so an unchanged countdown isn't
// re-pushed every heartbeat.
func runPusher(ctx context.Context, cfg config.Config, reg *registry.Registry, client *laapns.Client, logger *slog.Logger, pushSignal <-chan struct{}) {
	ticker := time.NewTicker(time.Duration(cfg.PushIntervalSeconds) * time.Second)
	defer ticker.Stop()
	prune := time.NewTicker(5 * time.Minute)
	defer prune.Stop()

	lastSig := make(map[string]string)

	cycle := func() {
		now := time.Now()
		pushes := reg.Snapshot(now)
		seen := make(map[string]struct{}, len(pushes))
		for _, p := range pushes {
			seen[p.ActivityID] = struct{}{}
			sig := arrivalsSignature(p.State.Arrivals)
			if lastSig[p.ActivityID] == sig {
				continue // countdown unchanged since last push - save the APNs budget
			}
			if err := client.PushUpdate(ctx, p.Token, p.State, p.StaleAfter); err != nil {
				logger.Error("apns push failed", "activity", p.ActivityID, "err", err)
				continue
			}
			lastSig[p.ActivityID] = sig
		}
		// Forget signatures for activities that have since deregistered.
		for id := range lastSig {
			if _, ok := seen[id]; !ok {
				delete(lastSig, id)
			}
		}
	}

	for {
		select {
		case <-ctx.Done():
			return
		case <-pushSignal:
			cycle()
		case <-ticker.C:
			cycle()
		case <-prune.C:
			if n := reg.PruneExpired(time.Now(), time.Minute); n > 0 {
				logger.Info("pruned expired predictions", "count", n)
			}
		}
	}
}

func arrivalsSignature(arrivals []registry.LiveArrival) string {
	b, _ := json.Marshal(arrivals)
	return string(b)
}

// --- Shared HTTP (Live Activity registration API + health) -----------------

func runHTTP(ctx context.Context, cfg config.Config, reg *registry.Registry, logger *slog.Logger) {
	handler := lahttpapi.NewHandler(reg, logger)
	mux := http.NewServeMux()
	handler.Routes(mux)
	mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte("ok"))
	})

	server := &http.Server{Addr: cfg.HTTPAddr, Handler: mux}
	go func() {
		logger.Info("apns-pusher listening", "addr", cfg.HTTPAddr)
		if err := server.ListenAndServe(); err != nil && err != http.ErrServerClosed {
			logger.Error("server exited", "err", err)
		}
	}()

	<-ctx.Done()
	shutdownCtx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	if err := server.Shutdown(shutdownCtx); err != nil {
		logger.Error("graceful shutdown failed", "err", err)
	}
}
