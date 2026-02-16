package config

import (
	"fmt"
	"os"
	"strconv"
	"strings"
	"time"
)

type Config struct {
	KafkaBootstrapServers string
	KafkaConsumerGroup    string
	TopicPredictions      string
	TopicVehicles         string
	TopicAlerts           string
	TopicDelayEvents      string

	PostgresDSN string

	MinIOEndpoint  string
	MinIOAccessKey string
	MinIOSecretKey string
	MinIOBucket    string
	MinIOUseSSL    bool

	ArchiveBatchMaxRecords int
	ArchiveBatchMaxAge     time.Duration

	HTTPAddr     string
	OTLPEndpoint string
}

func Load() Config {
	return Config{
		KafkaBootstrapServers:  getEnv("KAFKA_BOOTSTRAP_SERVERS", "localhost:9092"),
		KafkaConsumerGroup:     getEnv("KAFKA_CONSUMER_GROUP", "sink-writer"),
		TopicPredictions:       getEnv("KAFKA_TOPIC_PREDICTIONS", "mbta-raw-predictions"),
		TopicVehicles:          getEnv("KAFKA_TOPIC_VEHICLES", "mbta-raw-vehicles"),
		TopicAlerts:            getEnv("KAFKA_TOPIC_ALERTS", "mbta-raw-alerts"),
		TopicDelayEvents:       getEnv("KAFKA_TOPIC_DELAY_EVENTS", "mbta-delay-events"),
		PostgresDSN:            postgresDSN(),
		MinIOEndpoint:          getEnv("MINIO_ENDPOINT", "localhost:9000"),
		MinIOAccessKey:         getEnv("MINIO_ACCESS_KEY", "minioadmin"),
		MinIOSecretKey:         getEnv("MINIO_SECRET_KEY", "minioadmin"),
		MinIOBucket:            getEnv("MINIO_BUCKET", "mbtalive-datalake"),
		MinIOUseSSL:            getEnvBool("MINIO_USE_SSL", false),
		ArchiveBatchMaxRecords: getEnvInt("ARCHIVE_BATCH_MAX_RECORDS", 500),
		ArchiveBatchMaxAge:     time.Duration(getEnvInt("ARCHIVE_BATCH_MAX_AGE_SECONDS", 60)) * time.Second,
		HTTPAddr:               getEnv("HTTP_ADDR", ":8080"),
		OTLPEndpoint:           getEnv("OTEL_EXPORTER_OTLP_ENDPOINT", "otel-collector.observability.svc.cluster.local:4317"),
	}
}

func (c Config) KafkaBrokers() []string {
	return strings.Split(c.KafkaBootstrapServers, ",")
}

// postgresDSN prefers an explicit POSTGRES_DSN override, but otherwise builds
// the connection string from discrete PGHOST/PGPORT/PGUSER/PGPASSWORD/
// PGDATABASE parts - Kubernetes secrets can't concatenate two values (host and
// password come from different sources: the CloudNativePG-managed Cluster and
// the mbtalive-db-credentials Secret) into one env var natively, so the
// Deployment injects the parts and this assembles them.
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

func getEnv(key, fallback string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return fallback
}

func getEnvInt(key string, fallback int) int {
	v := os.Getenv(key)
	if v == "" {
		return fallback
	}
	n, err := strconv.Atoi(v)
	if err != nil {
		return fallback
	}
	return n
}

func getEnvBool(key string, fallback bool) bool {
	v := os.Getenv(key)
	if v == "" {
		return fallback
	}
	b, err := strconv.ParseBool(v)
	if err != nil {
		return fallback
	}
	return b
}
