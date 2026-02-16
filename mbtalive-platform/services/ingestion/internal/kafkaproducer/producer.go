// Package kafkaproducer wraps segmentio/kafka-go (pure Go, no cgo/librdkafka
// build dependency - simpler to containerize than confluent-kafka-go for a
// service this size).
package kafkaproducer

import (
	"context"
	"time"

	kafka "github.com/segmentio/kafka-go"
)

type Producer struct {
	writer *kafka.Writer
}

func New(brokers []string, topic string) *Producer {
	return &Producer{
		writer: &kafka.Writer{
			Addr:  kafka.TCP(brokers...),
			Topic: topic,
			// Hash balancer: the same key (route ID) always maps to the same
			// partition, which is what per-route ordering depends on.
			Balancer:     &kafka.Hash{},
			RequiredAcks: kafka.RequireOne,
			BatchTimeout: 100 * time.Millisecond,
			Async:        false,
		},
	}
}

// Publish keys the message by route ID so all events for a route land on the
// same partition and are processed in order by downstream consumers.
func (p *Producer) Publish(ctx context.Context, routeKey string, value []byte) error {
	return p.PublishWithHeaders(ctx, routeKey, value, nil)
}

// PublishWithHeaders is what carries a trace context ("traceparent") onto the
// message, so a downstream consumer can continue the same distributed trace
// across the Kafka hop instead of starting a disconnected one.
func (p *Producer) PublishWithHeaders(ctx context.Context, routeKey string, value []byte, headers []kafka.Header) error {
	return p.writer.WriteMessages(ctx, kafka.Message{
		Key:     []byte(routeKey),
		Value:   value,
		Time:    time.Now(),
		Headers: headers,
	})
}

func (p *Producer) Close() error {
	return p.writer.Close()
}
