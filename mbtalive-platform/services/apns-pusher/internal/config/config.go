package config

import (
	"os"
	"strconv"
	"strings"
)

// Config for apns-pusher, the single APNs-delivery service. It carries two
// payload types - per-user notification alerts and Live Activity ContentState
// updates - which both just "hold an APNs connection and push", so they share
// one deployable, one cert path, and this one config.
type Config struct {
	KafkaBootstrapServers string

	// --- Notification delivery ---
	// KafkaTopicNotifications: per-user notifications from commute-notifier
	// (and generic ones from llm-gateway).
	KafkaTopicNotifications string
	// KafkaTopicDeviceTokens: compacted changelog of device push tokens per
	// user, hydrated into an in-memory lookup.
	KafkaTopicDeviceTokens     string
	NotificationsConsumerGroup string

	// --- Live Activity updates ---
	// KafkaTopicPredictions: raw predictions folded into per-activity
	// ContentState and pushed to APNs.
	KafkaTopicPredictions    string
	PredictionsConsumerGroup string
	// PushIntervalSeconds: heartbeat cadence so the lock-screen "minutes until"
	// counts down between MBTA events. Event-driven pushes happen on top.
	PushIntervalSeconds int

	HTTPAddr     string
	OTLPEndpoint string

	// --- APNs (token-based auth). All optional: an empty APNSKeyPath puts both
	// delivery paths in DRY-RUN mode - they build the exact APNs request then
	// log it instead of sending, so the service runs without an Apple auth key
	// (which needs the paid Apple Developer Program). Supply these to go live;
	// they're delivered via Vault/ESO (see terraform/modules/platform). ---
	APNSKeyPath  string // path to the .p8 auth key file
	APNSKeyID    string // 10-char Key ID from the Apple Developer portal
	APNSTeamID   string // 10-char Apple Developer Team ID
	APNSBundleID string // app bundle id, e.g. personal.MBTALive
	APNSHost     string // api.push.apple.com (prod) or api.sandbox.push.apple.com (dev)
}

func Load() Config {
	return Config{
		KafkaBootstrapServers:      getEnv("KAFKA_BOOTSTRAP_SERVERS", "localhost:9092"),
		KafkaTopicNotifications:    getEnv("KAFKA_TOPIC_NOTIFICATIONS", "mbta-notifications"),
		KafkaTopicDeviceTokens:     getEnv("KAFKA_TOPIC_DEVICE_TOKENS", "mbta-device-tokens"),
		NotificationsConsumerGroup: getEnv("NOTIFICATIONS_CONSUMER_GROUP", "apns-pusher-notifications"),
		KafkaTopicPredictions:      getEnv("KAFKA_TOPIC_PREDICTIONS", "mbta-raw-predictions"),
		PredictionsConsumerGroup:   getEnv("PREDICTIONS_CONSUMER_GROUP", "apns-pusher-liveactivity"),
		PushIntervalSeconds:        getEnvInt("PUSH_INTERVAL_SECONDS", 30),
		HTTPAddr:                   getEnv("HTTP_ADDR", ":8080"),
		OTLPEndpoint:               getEnv("OTEL_EXPORTER_OTLP_ENDPOINT", "otel-collector.observability.svc.cluster.local:4317"),
		APNSKeyPath:                os.Getenv("APNS_KEY_PATH"),
		APNSKeyID:                  os.Getenv("APNS_KEY_ID"),
		APNSTeamID:                 os.Getenv("APNS_TEAM_ID"),
		APNSBundleID:               getEnv("APNS_BUNDLE_ID", "personal.MBTALive"),
		APNSHost:                   getEnv("APNS_HOST", "api.sandbox.push.apple.com"),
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
	if v := os.Getenv(key); v != "" {
		if n, err := strconv.Atoi(v); err == nil {
			return n
		}
	}
	return fallback
}
