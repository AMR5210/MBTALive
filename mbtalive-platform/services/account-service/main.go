// Command account-service is this platform's identity and per-user data
// service: it verifies Apple/Google Sign-In identity tokens, issues this
// service's own short-lived session JWTs, and owns the per-user state the
// app needs synced across devices - commute reminders (see internal/account
// and README.md for why login gates commute sync specifically, rather than
// the rest of the app).
//
// Cluster-internal only (ClusterIP, see k8s/deployment.yaml), consistent
// with every other service in this platform - see docs/deployment.md's
// "Why no LoadBalancer Service".
package main

import (
	"context"
	"crypto/rsa"
	"crypto/x509"
	"encoding/pem"
	"errors"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"mbtalive-platform/account-service/internal/account"
	"mbtalive-platform/account-service/internal/commutepub"
	"mbtalive-platform/account-service/internal/config"
	"mbtalive-platform/account-service/internal/identity"
	"mbtalive-platform/account-service/internal/store"
	"mbtalive-platform/account-service/internal/telemetry"
	"mbtalive-platform/account-service/internal/token"
)

func main() {
	logger := slog.New(slog.NewJSONHandler(os.Stdout, nil))
	cfg := config.Load()

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()

	shutdownTelemetry, err := telemetry.Setup(ctx, "mbtalive-account-service", cfg.OTLPEndpoint)
	if err != nil {
		logger.Error("failed to set up telemetry", "err", err)
		os.Exit(1)
	}
	defer func() {
		shutdownCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_ = shutdownTelemetry(shutdownCtx)
	}()

	privateKey, err := parseRSAPrivateKey(cfg.JWTPrivateKeyPEM)
	if err != nil {
		logger.Error("failed to parse JWT signing key", "err", err)
		os.Exit(1)
	}
	tokenIssuer := token.NewIssuer(privateKey, cfg.AccessTokenTTL)

	providers := map[string]account.ProviderVerifier{}
	if cfg.AppleAudience != "" {
		v, err := identity.NewVerifier(ctx, cfg.AppleJWKSURL, cfg.AppleIssuer, cfg.AppleAudience)
		if err != nil {
			logger.Error("failed to set up Apple identity verifier", "err", err)
			os.Exit(1)
		}
		providers["apple"] = v
	} else {
		logger.Warn("APPLE_AUDIENCE not set - Sign in with Apple is disabled")
	}
	if cfg.GoogleAudience != "" {
		v, err := identity.NewVerifier(ctx, cfg.GoogleJWKSURL, cfg.GoogleIssuer, cfg.GoogleAudience)
		if err != nil {
			logger.Error("failed to set up Google identity verifier", "err", err)
			os.Exit(1)
		}
		providers["google"] = v
	} else {
		logger.Warn("GOOGLE_AUDIENCE not set - Google Sign-In is disabled")
	}

	db, err := store.Connect(ctx, cfg.PostgresDSN)
	if err != nil {
		logger.Error("failed to connect to postgres", "err", err)
		os.Exit(1)
	}
	defer db.Close()
	if err := db.Migrate(ctx); err != nil {
		logger.Error("failed to run migrations", "err", err)
		os.Exit(1)
	}

	handler := account.NewHandler(db, tokenIssuer, providers, cfg.RefreshTokenTTL, logger)

	// Publishing commute changes to Kafka is optional - without it the service
	// still runs, commute-notifier just receives no updates.
	if brokers := cfg.KafkaBrokers(); len(brokers) > 0 {
		publisher := commutepub.New(brokers, cfg.KafkaTopicCommutes)
		defer func() { _ = publisher.Close() }()
		handler.SetCommutePublisher(publisher)
		logger.Info("commute-change publishing enabled", "topic", cfg.KafkaTopicCommutes)
	} else {
		logger.Warn("KAFKA_BOOTSTRAP_SERVERS not set - commute changes will not be published")
	}

	mux := http.NewServeMux()
	handler.Routes(mux)
	mux.HandleFunc("GET /.well-known/jwks.json", tokenIssuer.JWKSHandler())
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
		logger.Info("account-service listening", "addr", cfg.HTTPAddr)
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

// parseRSAPrivateKey accepts either PKCS1 ("RSA PRIVATE KEY", what
// Terraform's tls_private_key resource emits) or PKCS8 ("PRIVATE KEY") PEM,
// since which one a given key-generation tool produces isn't worth failing
// startup over.
func parseRSAPrivateKey(pemStr string) (*rsa.PrivateKey, error) {
	if pemStr == "" {
		return nil, errors.New("JWT_PRIVATE_KEY_PEM is required")
	}
	block, _ := pem.Decode([]byte(pemStr))
	if block == nil {
		return nil, errors.New("JWT_PRIVATE_KEY_PEM is not valid PEM")
	}
	if key, err := x509.ParsePKCS1PrivateKey(block.Bytes); err == nil {
		return key, nil
	}
	parsed, err := x509.ParsePKCS8PrivateKey(block.Bytes)
	if err != nil {
		return nil, errors.New("failed to parse RSA private key (tried PKCS1 and PKCS8)")
	}
	key, ok := parsed.(*rsa.PrivateKey)
	if !ok {
		return nil, errors.New("JWT_PRIVATE_KEY_PEM is not an RSA key")
	}
	return key, nil
}
