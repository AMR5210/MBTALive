// Package commutepub publishes commute create/update/delete events to the
// log-compacted mbta-commutes Kafka topic, so commute-notifier can maintain a
// materialized view of every rider's saved commute and decide which service
// alerts affect them.
//
// Keyed by commute id: compaction keeps the latest value per commute, and a
// delete is a tombstone (nil value) so compaction eventually reclaims it.
// Publishing is best-effort from the account-service handlers' perspective -
// the source of truth is Postgres; a dropped event just means the notifier's
// cache is briefly stale until the next change (an outbox pattern would make
// it exactly-once).
//
// Mirrors ingestion's internal/kafkaproducer (segmentio/kafka-go, pure Go).
package commutepub

import (
	"context"
	"encoding/json"
	"time"

	kafka "github.com/segmentio/kafka-go"
	"go.opentelemetry.io/otel"

	"mbtalive-platform/account-service/internal/account"
	"mbtalive-platform/account-service/internal/telemetry"
)

type Publisher struct {
	writer *kafka.Writer
}

func New(brokers []string, topic string) *Publisher {
	return &Publisher{
		writer: &kafka.Writer{
			Addr:  kafka.TCP(brokers...),
			Topic: topic,
			// Hash balancer keyed by commute id: every event for a commute
			// lands on the same partition, so compaction and ordering per
			// commute both hold.
			Balancer:     &kafka.Hash{},
			RequiredAcks: kafka.RequireOne,
			BatchTimeout: 100 * time.Millisecond,
			Async:        false,
		},
	}
}

// commuteEnvelope is the on-wire contract with commute-notifier's
// app/wire.py:parse_commute_message. Duplicated rather than shared (a small
// contract, not shared internals) - the convention every producer in this
// platform follows.
type commuteEnvelope struct {
	EventType  string          `json:"event_type"`
	Commute    *commutePayload `json:"commute,omitempty"`
	IngestedAt time.Time       `json:"ingested_at"`
}

type commutePayload struct {
	ID                  string `json:"id"`
	UserID              string `json:"user_id"`
	RouteID             string `json:"route_id"`
	RouteName           string `json:"route_name"`
	StopID              string `json:"stop_id"`
	StopName            string `json:"stop_name"`
	DirectionID         int    `json:"direction_id"`
	DirectionName       string `json:"direction_name"`
	ArrivalHour         int    `json:"arrival_hour"`
	ArrivalMinute       int    `json:"arrival_minute"`
	TotalTravelMinutes  int    `json:"total_travel_minutes"`
	NotifyMinutesBefore int    `json:"notify_minutes_before"`
	ActiveDays          []int  `json:"active_days"`
	IsEnabled           bool   `json:"is_enabled"`
}

// PublishUpsert emits the current state of a commute after a create or update.
func (p *Publisher) PublishUpsert(ctx context.Context, userID string, c account.Commute) error {
	value, err := marshalUpsert(userID, c, time.Now().UTC())
	if err != nil {
		return err
	}
	return p.write(ctx, c.ID, value)
}

// marshalUpsert builds the on-wire upsert envelope. Extracted from
// PublishUpsert so the wire contract with commute-notifier can be unit-tested
// without a Kafka broker.
func marshalUpsert(userID string, c account.Commute, ingestedAt time.Time) ([]byte, error) {
	envelope := commuteEnvelope{
		EventType:  "upsert",
		IngestedAt: ingestedAt,
		Commute: &commutePayload{
			ID:                  c.ID,
			UserID:              userID,
			RouteID:             c.RouteID,
			RouteName:           c.RouteName,
			StopID:              c.StopID,
			StopName:            c.StopName,
			DirectionID:         c.DirectionID,
			DirectionName:       c.DirectionName,
			ArrivalHour:         c.ArrivalHour,
			ArrivalMinute:       c.ArrivalMinute,
			TotalTravelMinutes:  c.TotalTravelMinutes,
			NotifyMinutesBefore: c.NotifyMinutesBefore,
			ActiveDays:          c.ActiveDays,
			IsEnabled:           c.IsEnabled,
		},
	}
	return json.Marshal(envelope)
}

// PublishDelete emits a compaction tombstone (nil value) for a deleted commute.
func (p *Publisher) PublishDelete(ctx context.Context, commuteID string) error {
	return p.write(ctx, commuteID, nil)
}

func (p *Publisher) write(ctx context.Context, key string, value []byte) error {
	var headers []kafka.Header
	otel.GetTextMapPropagator().Inject(ctx, telemetry.KafkaHeaderCarrier{Headers: &headers})
	return p.writer.WriteMessages(ctx, kafka.Message{
		Key:     []byte(key),
		Value:   value,
		Time:    time.Now(),
		Headers: headers,
	})
}

func (p *Publisher) Close() error {
	return p.writer.Close()
}
