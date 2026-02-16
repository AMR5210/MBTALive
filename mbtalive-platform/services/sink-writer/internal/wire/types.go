// Package wire duplicates the minimal Kafka message shapes this consumer
// reads - same rationale as delay-detector's internal/wire: each service in
// this platform builds and deploys independently, so the contract between
// them is Kafka + JSON, not a shared Go package.
package wire

import (
	"encoding/json"
	"time"
)

type EventType string

const (
	EventReset  EventType = "reset"
	EventAdd    EventType = "add"
	EventUpdate EventType = "update"
	EventRemove EventType = "remove"
)

// RawEnvelope mirrors the ingestion service's Envelope for the three raw
// topics (predictions/vehicles/alerts) - sink-writer archives these verbatim,
// so it only needs enough structure to route and partition them, not to
// fully decode MBTA's attributes.
type RawEnvelope struct {
	EventType  EventType       `json:"event_type"`
	RouteID    string          `json:"route_id"`
	Resource   *RawResource    `json:"resource,omitempty"`
	Removed    json.RawMessage `json:"removed,omitempty"`
	IngestedAt time.Time       `json:"ingested_at"`
}

type RawResource struct {
	ID            string          `json:"id"`
	Type          string          `json:"type"`
	Attributes    json.RawMessage `json:"attributes"`
	Relationships Relationships   `json:"relationships"`
}

type Relationships struct {
	Trip *RelationshipRef `json:"trip,omitempty"`
	Stop *RelationshipRef `json:"stop,omitempty"`
}

type RelationshipRef struct {
	Data *ResourceRef `json:"data"`
}

type ResourceRef struct {
	ID string `json:"id"`
}

// PredictionAttributes - just enough of MBTALive/MBTAModels.swift's
// PredictionResponse.Attributes to decide whether a prediction is a real
// observed arrival worth deduping into observed_arrivals.
type PredictionAttributes struct {
	ArrivalTime *string `json:"arrival_time"`
}

func (r RawResource) TripID() string {
	if r.Relationships.Trip == nil || r.Relationships.Trip.Data == nil {
		return ""
	}
	return r.Relationships.Trip.Data.ID
}

func (r RawResource) StopID() string {
	if r.Relationships.Stop == nil || r.Relationships.Stop.Data == nil {
		return ""
	}
	return r.Relationships.Stop.Data.ID
}

// DelayEvent mirrors delay-detector's wire.DelayEvent - the payload on
// mbta-delay-events.
type DelayEvent struct {
	RouteID       string    `json:"route_id"`
	TripID        string    `json:"trip_id"`
	StopID        string    `json:"stop_id"`
	DirectionID   int       `json:"direction_id"`
	ScheduledTime time.Time `json:"scheduled_time"`
	PredictedTime time.Time `json:"predicted_time"`
	DelaySeconds  int       `json:"delay_seconds"`
	Severity      string    `json:"severity"`
	DetectedAt    time.Time `json:"detected_at"`
	IngestedAt    time.Time `json:"ingested_at"` // forwarded from the originating prediction, for e2e latency
}
