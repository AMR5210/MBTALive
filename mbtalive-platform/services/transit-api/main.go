// Command transit-api is the platform's Backend-for-Frontend for MBTA's v3
// API: the mobile app calls it instead of MBTA directly. It holds the MBTA
// API key server-side, caches responses so N devices collapse into one
// upstream call per window, and exposes a stable /v1 contract the app owns,
// decoupling client releases from MBTA's response schema.
//
// Cluster-internal (ClusterIP), reachable via `kubectl port-forward`; a
// public deployment goes behind the Envoy Gateway + cert-manager ingress
// (terraform/modules/platform/ingress.tf).
package main

import (
	"context"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"mbtalive-platform/transit-api/internal/attest"
	"mbtalive-platform/transit-api/internal/cache"
	"mbtalive-platform/transit-api/internal/config"
	"mbtalive-platform/transit-api/internal/hotcache"
	"mbtalive-platform/transit-api/internal/mbta"
	"mbtalive-platform/transit-api/internal/telemetry"
	"mbtalive-platform/transit-api/internal/transit"
)

func main() {
	logger := slog.New(slog.NewJSONHandler(os.Stdout, nil))
	cfg := config.Load()

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()

	shutdownTelemetry, err := telemetry.Setup(ctx, "mbtalive-transit-api", cfg.OTLPEndpoint)
	if err != nil {
		logger.Error("failed to set up telemetry", "err", err)
		os.Exit(1)
	}
	defer func() {
		shutdownCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_ = shutdownTelemetry(shutdownCtx)
	}()

	if cfg.MBTAAPIKey == "" {
		// Still works on MBTA's anonymous tier, but heavily rate-limited -
		// surface it rather than silently degrade.
		logger.Warn("MBTA_API_KEY not set - using anonymous (rate-limited) tier")
	}

	client := mbta.New(cfg.MBTABaseURL, cfg.MBTAAPIKey, cfg.MBTATimeout)
	handler := transit.NewHandler(client, client.StreamURL, cache.New(), cfg.PredictionsTTL, cfg.AlertsTTL, logger)

	// Optional Kafka-fed hot cache: serve /v1/predictions from the ingestion
	// stream, falling back to the MBTA proxy on a miss. Started here so it
	// begins filling before traffic arrives.
	if cfg.HotCacheEnabled {
		// Child->parent stop map so the app's parent-station queries hit the
		// cache. Best-effort: an empty map just means parent queries miss and
		// proxy (still correct), so a failed fetch never blocks startup.
		parentOf, err := client.StopParents(ctx)
		if err != nil {
			logger.Warn("hot cache: stop-parent map fetch failed, parent queries will proxy", "err", err)
			parentOf = map[string]string{}
		}
		store := hotcache.NewStore(parentOf)
		host, _ := os.Hostname()
		groupID := "transit-api-hotcache-" + host
		consumer := hotcache.NewConsumer(cfg.KafkaBrokers, cfg.KafkaTopicPredictions, groupID, store, logger)
		go consumer.Run(ctx)
		handler.SetHotStore(store)
		logger.Info("hot cache enabled", "topic", cfg.KafkaTopicPredictions, "brokers", cfg.KafkaBrokers)
	}

	// The /v1 data routes live on their own mux so App Attest (when enabled)
	// can wrap them while leaving /healthz and the attest endpoints open.
	dataMux := http.NewServeMux()
	handler.Routes(dataMux)

	root := http.NewServeMux()
	root.HandleFunc("GET /healthz", func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte("ok"))
	})

	if cfg.AppAttestEnabled {
		verifier := attest.NewVerifier(cfg.AppAttestAppID, cfg.AppAttestProduction)
		root.HandleFunc("GET /v1/attest/challenge", verifier.ChallengeHandler)
		root.HandleFunc("POST /v1/attest/register", verifier.RegisterHandler)
		root.Handle("/v1/", verifier.Middleware(dataMux))
		logger.Info("App Attest enabled", "app_id", cfg.AppAttestAppID, "production", cfg.AppAttestProduction)
	} else {
		root.Handle("/v1/", dataMux)
	}

	instrumented, err := telemetry.Middleware(root)
	if err != nil {
		logger.Error("failed to set up request middleware", "err", err)
		os.Exit(1)
	}

	server := &http.Server{Addr: cfg.HTTPAddr, Handler: instrumented}
	go func() {
		logger.Info("transit-api listening", "addr", cfg.HTTPAddr, "mbta", cfg.MBTABaseURL)
		if err := server.ListenAndServe(); err != nil && err != http.ErrServerClosed {
			logger.Error("server exited", "err", err)
		}
	}()

	<-ctx.Done()
	logger.Info("shutting down")
	shutdownCtx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	if err := server.Shutdown(shutdownCtx); err != nil {
		logger.Error("graceful shutdown failed", "err", err)
	}
}
