// Package config loads transit-api's settings from the environment, same
// discrete-env-var pattern as the other Go services. The MBTA API key lives
// here (from a Kubernetes Secret via env), NOT in the mobile app - keeping it
// server-side is the whole point of this service: it's the platform's edge to
// MBTA's v3 API so the client never holds a third-party credential and every
// device shares one cache + one rate-limit budget.
package config

import (
	"os"
	"strings"
	"time"
)

type Config struct {
	HTTPAddr     string
	OTLPEndpoint string

	// MBTABaseURL is MBTA's v3 API; MBTAAPIKey is appended server-side to
	// every upstream request. An empty key still works (MBTA's low
	// anonymous tier) but is heavily rate-limited - a warning is logged.
	MBTABaseURL string
	MBTAAPIKey  string

	// Per-endpoint cache TTLs. Predictions are near-real-time so the window
	// is short; alerts change infrequently so they cache longer. This is the
	// shared cache that collapses N devices into 1 upstream call per window.
	PredictionsTTL time.Duration
	AlertsTTL      time.Duration

	// MBTATimeout bounds each upstream MBTA request so a slow upstream can't
	// blow the read API's tail latency (p99). Kept well under PredictionsTTL:
	// most reads are served by the hot cache or the fresh proxy cache, and on a
	// timeout the handler serves the last cached value rather than failing.
	MBTATimeout time.Duration

	// App Attest gates the /v1 data routes on a valid device attestation.
	// Off by default (Simulator can't attest); AppID is "<TeamID>.<bundleID>",
	// Production=false uses the development attestation environment.
	AppAttestEnabled    bool
	AppAttestAppID      string
	AppAttestProduction bool

	// Hot cache: serve /v1/predictions from the ingestion Kafka stream instead
	// of proxying MBTA per request. Off by default; falls back to the proxy on
	// any miss, so it's a pure optimization.
	HotCacheEnabled       bool
	KafkaBrokers          []string
	KafkaTopicPredictions string
}

func Load() Config {
	return Config{
		HTTPAddr:       getEnv("HTTP_ADDR", ":8080"),
		OTLPEndpoint:   getEnv("OTEL_EXPORTER_OTLP_ENDPOINT", "otel-collector.observability.svc.cluster.local:4317"),
		MBTABaseURL:    getEnv("MBTA_BASE_URL", "https://api-v3.mbta.com"),
		MBTAAPIKey:     os.Getenv("MBTA_API_KEY"),
		PredictionsTTL: getEnvDuration("PREDICTIONS_TTL", 15*time.Second),
		AlertsTTL:      getEnvDuration("ALERTS_TTL", 60*time.Second),
		MBTATimeout:    getEnvDuration("MBTA_TIMEOUT", 4*time.Second),

		AppAttestEnabled:    os.Getenv("APP_ATTEST_ENABLED") == "true",
		AppAttestAppID:      os.Getenv("APP_ATTEST_APP_ID"),
		AppAttestProduction: os.Getenv("APP_ATTEST_PRODUCTION") == "true",

		HotCacheEnabled:       getEnv("HOT_CACHE_ENABLED", "true") != "false",
		KafkaBrokers:          splitCSV(getEnv("KAFKA_BROKERS", "mbtalive-kafka-bootstrap.mbtalive.svc.cluster.local:9092")),
		KafkaTopicPredictions: getEnv("KAFKA_TOPIC_PREDICTIONS", "mbta-raw-predictions"),
	}
}

func splitCSV(s string) []string {
	var out []string
	for _, part := range strings.Split(s, ",") {
		if p := strings.TrimSpace(part); p != "" {
			out = append(out, p)
		}
	}
	return out
}

func getEnv(key, fallback string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return fallback
}

func getEnvDuration(key string, fallback time.Duration) time.Duration {
	if v := os.Getenv(key); v != "" {
		if d, err := time.ParseDuration(v); err == nil {
			return d
		}
	}
	return fallback
}
