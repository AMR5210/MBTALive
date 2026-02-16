package config

import (
	"os"
	"strconv"
	"strings"
)

type Config struct {
	MBTAAPIKey  string
	MBTABaseURL string
	// RouteIDs is the fixed list of subway routes to keep schedules cached
	// for - Red, Orange, Blue, the four Green Line branches, Mattapan, Silver.
	// Fixed rather than discovered at startup since it changes only if MBTA
	// restructures the subway system.
	RouteIDs []string

	KafkaBootstrapServers string
	KafkaTopicIn          string
	KafkaTopicOut         string
	KafkaConsumerGroup    string

	ScheduleRefreshMinutes int
	MinorDelaySeconds      int
	MajorDelaySeconds      int

	RedisAddr     string
	RedisPassword string

	HTTPAddr     string
	OTLPEndpoint string
}

func Load() Config {
	return Config{
		MBTAAPIKey:             os.Getenv("MBTA_API_KEY"),
		MBTABaseURL:            getEnv("MBTA_BASE_URL", "https://api-v3.mbta.com"),
		RouteIDs:               strings.Split(getEnv("MBTA_ROUTE_IDS", "Red,Orange,Blue,Green-B,Green-C,Green-D,Green-E,Mattapan"), ","),
		KafkaBootstrapServers:  getEnv("KAFKA_BOOTSTRAP_SERVERS", "localhost:9092"),
		KafkaTopicIn:           getEnv("KAFKA_TOPIC_IN", "mbta-raw-predictions"),
		KafkaTopicOut:          getEnv("KAFKA_TOPIC_OUT", "mbta-delay-events"),
		KafkaConsumerGroup:     getEnv("KAFKA_CONSUMER_GROUP", "delay-detector"),
		ScheduleRefreshMinutes: getEnvInt("SCHEDULE_REFRESH_MINUTES", 60),
		MinorDelaySeconds:      getEnvInt("MINOR_DELAY_SECONDS", 180),
		MajorDelaySeconds:      getEnvInt("MAJOR_DELAY_SECONDS", 480),
		RedisAddr:              getEnv("REDIS_ADDR", "localhost:6379"),
		RedisPassword:          os.Getenv("REDIS_PASSWORD"),
		HTTPAddr:               getEnv("HTTP_ADDR", ":8080"),
		OTLPEndpoint:           getEnv("OTEL_EXPORTER_OTLP_ENDPOINT", "otel-collector.observability.svc.cluster.local:4317"),
	}
}

func (c Config) KafkaBrokers() []string {
	return strings.Split(c.KafkaBootstrapServers, ",")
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
