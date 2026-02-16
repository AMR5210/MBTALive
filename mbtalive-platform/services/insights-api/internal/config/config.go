package config

import (
	"fmt"
	"os"
)

type Config struct {
	PostgresDSN  string
	HTTPAddr     string
	OTLPEndpoint string

	// Bedrock powers the /v1/insights-summary endpoint (one plain-English line
	// about how the rider's line has been performing). Bedrock-only, no
	// fallback: if credentials aren't configured the endpoint returns 503 and
	// the app simply omits the summary. AWSRegion + creds come from the
	// standard AWS chain (env, ~/.aws, or IRSA).
	AWSRegion      string
	BedrockModelID string
}

func Load() Config {
	return Config{
		PostgresDSN:    postgresDSN(),
		HTTPAddr:       getEnv("HTTP_ADDR", ":8080"),
		OTLPEndpoint:   getEnv("OTEL_EXPORTER_OTLP_ENDPOINT", "otel-collector.observability.svc.cluster.local:4317"),
		AWSRegion:      getEnv("AWS_REGION", "us-east-1"),
		BedrockModelID: getEnv("BEDROCK_MODEL_ID", "us.amazon.nova-lite-v1:0"),
	}
}

func getEnv(key, fallback string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return fallback
}

// postgresDSN mirrors sink-writer's internal/config.postgresDSN - same
// reasoning: PGHOST/PGUSER/etc. are supplied as discrete parts by the
// Deployment (host from CloudNativePG's Cluster, password from the
// mbtalive-db-credentials Secret), since Kubernetes can't concatenate two
// values from different sources into a single env var natively.
func postgresDSN() string {
	if dsn := os.Getenv("POSTGRES_DSN"); dsn != "" {
		return dsn
	}
	host := getEnv("PGHOST", "localhost")
	port := getEnv("PGPORT", "5432")
	user := getEnv("PGUSER", "mbtalive")
	password := getEnv("PGPASSWORD", "mbtalive")
	database := getEnv("PGDATABASE", "mbtalive")
	return fmt.Sprintf("postgres://%s:%s@%s:%s/%s", user, password, host, port, database)
}
