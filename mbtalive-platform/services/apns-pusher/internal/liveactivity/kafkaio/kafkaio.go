// Package kafkaio wraps segmentio/kafka-go's reader for this service's
// consume-one-topic shape - same thin wrapper the other consumers use.
package kafkaio

import (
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
