// Package config loads the ingestion service's runtime configuration from
// environment variables - no config files, so the same container image runs
// unmodified on kind, EKS, or GKE with just different env values injected by
// the Kubernetes Deployment manifest.
package config

import (
	"os"
	"strings"
)

type Config struct {
	// MBTAAPIKey is optional. Unauthenticated requests are capped at 20 req/min
	// by MBTA; a key raises that to 1000 req/min. Since this service holds a
	// small, fixed number of long-lived SSE connections rather than polling,
	// even the unauthenticated limit is enough - the key only matters for the
	// occasional REST lookups (route/stop metadata).
	MBTAAPIKey string

	// MBTABaseURL defaults to the public MBTA V3 API.
	MBTABaseURL string

	// RouteTypes selects which MBTA route_type values to stream. 0 = light
	// rail (Green Line, Mattapan), 1 = heavy rail (Red/Orange/Blue). Together
	// these are "the subway", excluding buses/commuter rail to keep event
	// volume and infra sizing proportional to this deployment.
	RouteTypes string

	KafkaBootstrapServers string
	KafkaTopicPredictions string
	KafkaTopicVehicles    string
	KafkaTopicAlerts      string

	OTLPEndpoint string
	HTTPAddr     string

	// Leader election (active/standby HA). A single MBTA SSE stream can't be
	// consumed by more than one producer without duplicating events onto Kafka,
	// so we run >1 replica and let exactly one hold a Kubernetes Lease and do
	// the work; the rest stand by and take over on failure. Auto-disabled when
	// not running in-cluster (local dev), or explicitly via LEADER_ELECTION=false.
	LeaderElection bool
	LeaseName      string
	Namespace      string
	PodName        string
}

func Load() Config {
	return Config{
		MBTAAPIKey:            os.Getenv("MBTA_API_KEY"),
		MBTABaseURL:           getEnv("MBTA_BASE_URL", "https://api-v3.mbta.com"),
		RouteTypes:            getEnv("MBTA_ROUTE_TYPES", "0,1"),
		KafkaBootstrapServers: getEnv("KAFKA_BOOTSTRAP_SERVERS", "localhost:9092"),
		KafkaTopicPredictions: getEnv("KAFKA_TOPIC_PREDICTIONS", "mbta-raw-predictions"),
		KafkaTopicVehicles:    getEnv("KAFKA_TOPIC_VEHICLES", "mbta-raw-vehicles"),
		KafkaTopicAlerts:      getEnv("KAFKA_TOPIC_ALERTS", "mbta-raw-alerts"),
		OTLPEndpoint:          getEnv("OTEL_EXPORTER_OTLP_ENDPOINT", "otel-collector.observability.svc.cluster.local:4317"),
		HTTPAddr:              getEnv("HTTP_ADDR", ":8080"),
		LeaderElection:        getEnv("LEADER_ELECTION", "true") != "false",
		LeaseName:             getEnv("LEASE_NAME", "ingestion-leader"),
		Namespace:             getEnv("POD_NAMESPACE", "mbtalive"),
		PodName:               os.Getenv("POD_NAME"),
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
