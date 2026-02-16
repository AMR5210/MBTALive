// Package kafkaio wraps segmentio/kafka-go's reader for this service's
// consume shape - same thin wrapper the other consumers use.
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

// NewHydratorReader reads a compacted topic from the very beginning to
// materialize full state. Pair it with a unique per-process group id so every
// restart replays the whole log (StartOffset is only honored for a group with
// no committed offset).
func NewHydratorReader(brokers []string, topic, groupID string) *kafka.Reader {
	return kafka.NewReader(kafka.ReaderConfig{
		Brokers:     brokers,
		Topic:       topic,
		GroupID:     groupID,
		StartOffset: kafka.FirstOffset,
		MinBytes:    1,
		MaxBytes:    10e6,
		MaxWait:     time.Second,
	})
}
