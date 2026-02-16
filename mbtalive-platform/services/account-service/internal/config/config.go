package config

import (
	"fmt"
	"os"
	"strings"
	"time"
)

type Config struct {
	PostgresDSN  string
	HTTPAddr     string
	OTLPEndpoint string

	// Publishing commute changes to Kafka is optional: empty bootstrap servers
	// disables it (the service still runs, commute-notifier just doesn't get
	// updates). KafkaTopicCommutes is the compacted topic commute-notifier
	// materializes its view from.
	KafkaBootstrapServers string
	KafkaTopicCommutes    string

	// JWTPrivateKeyPEM signs and verifies this service's own session tokens -
	// see terraform/modules/platform/account-service.tf for how the keypair
	// is generated and delivered as a Secret.
	JWTPrivateKeyPEM string
	AccessTokenTTL   time.Duration
	RefreshTokenTTL  time.Duration

	// Apple/Google JWKS/issuer/audience - audience is this app's own
	// identifier registered with each provider (Apple Services ID / bundle
	// ID, Google OAuth client ID). Empty means that provider's login route
	// is disabled rather than started up misconfigured and silently unable
	// to verify anything from that provider - see main.go.
	AppleJWKSURL   string
	AppleIssuer    string
	AppleAudience  string
	GoogleJWKSURL  string
	GoogleIssuer   string
	GoogleAudience string
}

func Load() Config {
	return Config{
		PostgresDSN:           postgresDSN(),
		HTTPAddr:              getEnv("HTTP_ADDR", ":8080"),
		OTLPEndpoint:          getEnv("OTEL_EXPORTER_OTLP_ENDPOINT", "otel-collector.observability.svc.cluster.local:4317"),
		KafkaBootstrapServers: os.Getenv("KAFKA_BOOTSTRAP_SERVERS"),
		KafkaTopicCommutes:    getEnv("KAFKA_TOPIC_COMMUTES", "mbta-commutes"),
		JWTPrivateKeyPEM:      os.Getenv("JWT_PRIVATE_KEY_PEM"),
		AccessTokenTTL:        getDuration("ACCESS_TOKEN_TTL", 15*time.Minute),
		RefreshTokenTTL:       getDuration("REFRESH_TOKEN_TTL", 30*24*time.Hour),
		AppleJWKSURL:          getEnv("APPLE_JWKS_URL", "https://appleid.apple.com/auth/keys"),
		AppleIssuer:           getEnv("APPLE_ISSUER", "https://appleid.apple.com"),
		AppleAudience:         os.Getenv("APPLE_AUDIENCE"),
		GoogleJWKSURL:         getEnv("GOOGLE_JWKS_URL", "https://www.googleapis.com/oauth2/v3/certs"),
		GoogleIssuer:          getEnv("GOOGLE_ISSUER", "https://accounts.google.com"),
		GoogleAudience:        os.Getenv("GOOGLE_AUDIENCE"),
	}
}

// KafkaBrokers splits the comma-separated bootstrap servers, or returns nil
// when Kafka isn't configured (commute publishing then stays disabled).
func (c Config) KafkaBrokers() []string {
	if c.KafkaBootstrapServers == "" {
		return nil
	}
	return strings.Split(c.KafkaBootstrapServers, ",")
}

func getEnv(key, fallback string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return fallback
}

func getDuration(key string, fallback time.Duration) time.Duration {
	v := os.Getenv(key)
	if v == "" {
		return fallback
	}
	d, err := time.ParseDuration(v)
	if err != nil {
		return fallback
	}
	return d
}

// postgresDSN mirrors insights-api/sink-writer's internal/config.postgresDSN.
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
