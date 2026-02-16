// Command delay-detector consumes mbta-raw-predictions, joins each prediction
// against a periodically-refreshed schedule cache, and publishes a
// mbta-delay-events record whenever the predicted arrival is late enough to
// matter. It never talks to Kafka's predictions topic and the MBTA REST
// schedule endpoint for any other reason - all the actual decision logic
// lives in internal/detector, independently unit tested.
package main

import (
	"context"
	"encoding/json"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/redis/go-redis/v9"
	kafka "github.com/segmentio/kafka-go"
	"go.opentelemetry.io/otel"
	"go.opentelemetry.io/otel/attribute"
	otelmetric "go.opentelemetry.io/otel/metric"
	"go.opentelemetry.io/otel/trace"

	"mbtalive-platform/delay-detector/internal/config"
	"mbtalive-platform/delay-detector/internal/detector"
	"mbtalive-platform/delay-detector/internal/kafkaio"
	"mbtalive-platform/delay-detector/internal/schedule"
	"mbtalive-platform/delay-detector/internal/telemetry"
	"mbtalive-platform/delay-detector/internal/wire"
)

func main() {
	logger := slog.New(slog.NewJSONHandler(os.Stdout, nil))
	cfg := config.Load()

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()

	shutdownTelemetry, err := telemetry.Setup(ctx, "mbtalive-delay-detector", cfg.OTLPEndpoint)
	if err != nil {
		logger.Error("failed to set up telemetry", "err", err)
		os.Exit(1)
	}
	defer func() {
		shutdownCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_ = shutdownTelemetry(shutdownCtx)
	}()

	tracer := otel.Tracer("mbtalive/delay-detector")
	e2eLatency, err := otel.Meter("mbtalive/delay-detector").Float64Histogram(
		"mbtalive_e2e_latency_seconds",
		otelmetric.WithDescription("Time from the originating MBTA event's ingestion to a delay-event being published"),
	)
	if err != nil {
		logger.Error("failed to create e2e latency histogram", "err", err)
		os.Exit(1)
	}

	redisClient := redis.NewClient(&redis.Options{
		Addr:     cfg.RedisAddr,
		Password: cfg.RedisPassword,
	})
	defer redisClient.Close()

	scheduleCache := schedule.New(redisClient, cfg.MBTABaseURL, cfg.MBTAAPIKey, cfg.RouteIDs, logger)
	if err := scheduleCache.Refresh(ctx); err != nil {
		logger.Error("initial schedule refresh failed - continuing, will retry on next tick", "err", err)
	}
	go runScheduleRefreshLoop(ctx, scheduleCache, time.Duration(cfg.ScheduleRefreshMinutes)*time.Minute, logger)

	reader := kafkaio.NewReader(cfg.KafkaBrokers(), cfg.KafkaTopicIn, cfg.KafkaConsumerGroup)
	writer := kafkaio.NewWriter(cfg.KafkaBrokers(), cfg.KafkaTopicOut)
	defer reader.Close()
	defer writer.Close()

	thresholds := detector.Thresholds{MinorSeconds: cfg.MinorDelaySeconds, MajorSeconds: cfg.MajorDelaySeconds}

	go serveHealth(cfg.HTTPAddr, logger)

	logger.Info("delay-detector consuming", "topic", cfg.KafkaTopicIn, "group", cfg.KafkaConsumerGroup)
	for ctx.Err() == nil {
		msg, err := reader.FetchMessage(ctx)
		if err != nil {
			if ctx.Err() != nil {
				break
			}
			logger.Error("kafka fetch failed", "err", err)
			continue
		}

		// Continues the trace ingestion started - this message's headers
		// carry the "traceparent" ingestion injected when it published the
		// original prediction.
		msgCtx := otel.GetTextMapPropagator().Extract(ctx, telemetry.KafkaHeaderCarrier{Headers: &msg.Headers})

		var env wire.Envelope
		if err := json.Unmarshal(msg.Value, &env); err != nil {
			logger.Error("failed to decode envelope", "err", err)
			_ = reader.CommitMessages(ctx, msg)
			continue
		}

		spanCtx, span := tracer.Start(msgCtx, "delay-detector.process", trace.WithAttributes(
			attribute.String("route_id", env.RouteID),
		))

		if event, ok := detector.Evaluate(spanCtx, env, scheduleCache, thresholds, time.Now); ok {
			payload, err := json.Marshal(event)
			if err != nil {
				span.RecordError(err)
				logger.Error("failed to marshal delay event", "err", err)
			} else {
				var headers []kafka.Header
				otel.GetTextMapPropagator().Inject(spanCtx, telemetry.KafkaHeaderCarrier{Headers: &headers})

				if err := kafkaio.PublishWithHeaders(spanCtx, writer, event.RouteID, payload, headers); err != nil {
					span.RecordError(err)
					logger.Error("failed to publish delay event", "route", event.RouteID, "err", err)
				} else {
					logger.Info("delay event published", "route", event.RouteID, "trip", event.TripID, "delay_seconds", event.DelaySeconds, "severity", event.Severity)
					if !event.IngestedAt.IsZero() {
						e2eLatency.Record(spanCtx, time.Since(event.IngestedAt).Seconds(), otelmetric.WithAttributes(
							attribute.String("stage", "delay-detector"),
						))
					}
				}
			}
		}
		span.End()

		if err := reader.CommitMessages(ctx, msg); err != nil {
			logger.Error("failed to commit offset", "err", err)
		}
	}

	logger.Info("shutting down")
}

func runScheduleRefreshLoop(ctx context.Context, cache *schedule.Cache, interval time.Duration, logger *slog.Logger) {
	ticker := time.NewTicker(interval)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			if err := cache.Refresh(ctx); err != nil {
				logger.Error("scheduled schedule refresh failed", "err", err)
			}
		}
	}
}

func serveHealth(addr string, logger *slog.Logger) {
	mux := http.NewServeMux()
	mux.HandleFunc("/healthz", func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte("ok"))
	})
	logger.Info("health endpoint listening", "addr", addr)
	if err := http.ListenAndServe(addr, mux); err != nil {
		logger.Error("health server exited", "err", err)
	}
}
