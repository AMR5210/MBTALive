// Package kafkaio wraps segmentio/kafka-go's reader/writer for this service's
// specific consume-one-topic/produce-another shape.
package kafkaio

import (
	"context"
	"time"

	kafka "github.com/segmentio/kafka-go"
)

func NewReader(brokers []string, topic, groupID string) *kafka.Reader {
	return kafka.NewReader(kafka.ReaderConfig{
		Brokers:  brokers,
		Topic:    topic,
		GroupID:  groupID,
		MinBytes: 1,
		MaxBytes: 10e6,
		MaxWait:  time.Second,
	})
}

func NewWriter(brokers []string, topic string) *kafka.Writer {
	return &kafka.Writer{
		Addr:         kafka.TCP(brokers...),
		Topic:        topic,
		Balancer:     &kafka.Hash{}, // keep partitioning by route ID consistent with the ingestion producer
		RequiredAcks: kafka.RequireOne,
		BatchTimeout: 100 * time.Millisecond,
	}
}

func Publish(ctx context.Context, w *kafka.Writer, key string, value []byte) error {
	return PublishWithHeaders(ctx, w, key, value, nil)
}

// PublishWithHeaders carries a (possibly continued) trace context onto the
// outgoing message so downstream consumers (sink-writer, llm-gateway) stay
// part of the same distributed trace ingestion started.
func PublishWithHeaders(ctx context.Context, w *kafka.Writer, key string, value []byte, headers []kafka.Header) error {
	return w.WriteMessages(ctx, kafka.Message{Key: []byte(key), Value: value, Time: time.Now(), Headers: headers})
}
