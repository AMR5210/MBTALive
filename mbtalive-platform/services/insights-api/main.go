// Command insights-api is the read side of the platform's persistence layer:
// a small, dedicated HTTP API over the Postgres tables sink-writer writes,
// so the app's Insights tab (on-time performance, recent delays) has
// something to call. Separate from sink-writer - a CQRS-lite split - rather
// than bolting a read endpoint onto a service whose job is otherwise entirely
// "consume Kafka, write storage."
//
// Cluster-internal only (ClusterIP, see k8s/deployment.yaml) - consistent
// with the rest of this platform never provisioning a cloud LoadBalancer
// (see docs/deployment.md's "Why no LoadBalancer Service"). Reachable via
// `kubectl port-forward`; a real internet-facing deployment would need an
// Ingress/ALB, not built here to keep this platform's cost/teardown surface
// small.
package main

import (
	"context"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"mbtalive-platform/insights-api/internal/bedrock"
	"mbtalive-platform/insights-api/internal/config"
	"mbtalive-platform/insights-api/internal/insights"
	"mbtalive-platform/insights-api/internal/store"
	"mbtalive-platform/insights-api/internal/telemetry"
)

func main() {
	logger := slog.New(slog.NewJSONHandler(os.Stdout, nil))
	cfg := config.Load()

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()

	shutdownTelemetry, err := telemetry.Setup(ctx, "mbtalive-insights-api", cfg.OTLPEndpoint)
	if err != nil {
		logger.Error("failed to set up telemetry", "err", err)
		os.Exit(1)
	}
	defer func() {
		shutdownCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_ = shutdownTelemetry(shutdownCtx)
	}()

	db, err := store.Connect(ctx, cfg.PostgresDSN)
	if err != nil {
		logger.Error("failed to connect to postgres", "err", err)
		os.Exit(1)
	}
	defer db.Close()

	handler := insights.NewHandler(db, logger)

	// Optional Bedrock summarizer for /v1/insights-summary. Bedrock-only: if
	// the client can't be built we log and carry on - the endpoint just
	// returns 503 and the app omits the summary. Credentials resolve lazily
	// from the AWS chain (env / ~/.aws / IRSA) on the first call.
	if bc, err := bedrock.New(ctx, cfg.AWSRegion, cfg.BedrockModelID); err != nil {
		logger.Warn("bedrock summarizer disabled", "err", err)
	} else {
		handler.SetSummarizer(bc)
		logger.Info("bedrock summarizer enabled", "model", cfg.BedrockModelID, "region", cfg.AWSRegion)
	}

	mux := http.NewServeMux()
	handler.Routes(mux)
	mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte("ok"))
	})

	instrumented, err := telemetry.Middleware(mux)
	if err != nil {
		logger.Error("failed to set up request middleware", "err", err)
		os.Exit(1)
	}

	server := &http.Server{Addr: cfg.HTTPAddr, Handler: instrumented}
	go func() {
		logger.Info("insights-api listening", "addr", cfg.HTTPAddr)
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
