// Package wire duplicates the minimal slice of the ingestion service's Kafka
// message shape this consumer needs - same rationale as delay-detector's
// wire package: the contract is Kafka + JSON, not a shared Go type, and each
// service builds independently.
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

type Envelope struct {
	EventType  EventType  `json:"event_type"`
	RouteID    string     `json:"route_id"`
	Resource   *Resource  `json:"resource,omitempty"`
	Removed    *RemoveRef `json:"removed,omitempty"`
	IngestedAt time.Time  `json:"ingested_at"`
}

type Resource struct {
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

type RemoveRef struct {
	ID string `json:"id"`
}

// PredictionAttributes is the subset of a prediction's JSON:API attributes
// this service reads to place a train on the lock screen: when it arrives and
// which direction it's going.
type PredictionAttributes struct {
	ArrivalTime *string `json:"arrival_time"`
	DirectionID int     `json:"direction_id"`
}

func (r Resource) StopID() string {
	if r.Relationships.Stop == nil || r.Relationships.Stop.Data == nil {
		return ""
	}
	return r.Relationships.Stop.Data.ID
}
