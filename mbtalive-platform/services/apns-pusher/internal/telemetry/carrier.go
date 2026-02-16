package telemetry

import kafka "github.com/segmentio/kafka-go"

// KafkaHeaderCarrier adapts kafka-go's []kafka.Header to OTel's
// propagation.TextMapCarrier, so this bridge's delivery span continues the
// trace that started upstream (ingestion -> commute-notifier -> here). Mirrors
// ingestion's internal/telemetry/carrier.go.
type KafkaHeaderCarrier struct {
	Headers []kafka.Header
}

func (c KafkaHeaderCarrier) Get(key string) string {
	for _, h := range c.Headers {
		if h.Key == key {
			return string(h.Value)
		}
	}
	return ""
}

func (c KafkaHeaderCarrier) Set(key, value string) {}

func (c KafkaHeaderCarrier) Keys() []string {
	keys := make([]string, len(c.Headers))
	for i, h := range c.Headers {
		keys[i] = h.Key
	}
	return keys
}
