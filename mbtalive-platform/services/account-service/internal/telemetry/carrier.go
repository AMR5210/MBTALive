package telemetry

import kafka "github.com/segmentio/kafka-go"

// KafkaHeaderCarrier adapts kafka-go's []kafka.Header to OTel's
// propagation.TextMapCarrier, so a trace context can ride along as a
// "traceparent" Kafka message header. account-service is otherwise a pure HTTP
// API, but when it publishes commute changes to mbta-commutes it becomes a
// producer, and this lets commute-notifier's consumer span continue the same
// trace as the HTTP request that changed the commute. Mirrors ingestion's
// internal/telemetry/carrier.go.
type KafkaHeaderCarrier struct {
	Headers *[]kafka.Header
}

func (c KafkaHeaderCarrier) Get(key string) string {
	for _, h := range *c.Headers {
		if h.Key == key {
			return string(h.Value)
		}
	}
	return ""
}

func (c KafkaHeaderCarrier) Set(key, value string) {
	for i, h := range *c.Headers {
		if h.Key == key {
			(*c.Headers)[i].Value = []byte(value)
			return
		}
	}
	*c.Headers = append(*c.Headers, kafka.Header{Key: key, Value: []byte(value)})
}

func (c KafkaHeaderCarrier) Keys() []string {
	keys := make([]string, len(*c.Headers))
	for i, h := range *c.Headers {
		keys[i] = h.Key
	}
	return keys
}
