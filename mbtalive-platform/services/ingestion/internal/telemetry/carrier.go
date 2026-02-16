package telemetry

import kafka "github.com/segmentio/kafka-go"

// KafkaHeaderCarrier adapts kafka-go's []kafka.Header to OTel's
// propagation.TextMapCarrier, so a trace context can ride along as a
// "traceparent" Kafka message header - the mechanism that makes it possible
// for delay-detector's consumer span to be a child of the span that produced
// the message here, even though the two only ever communicate through Kafka.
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
