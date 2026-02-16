// Package wire duplicates the minimal slice of the ingestion service's Kafka
// message shape this consumer needs. Not a shared Go module across services -
// each service in this platform builds and deploys independently, and a shared
// internal package would recouple them at build time. The wire contract is
// Kafka + JSON, not Go types; this is that contract's Go-side documentation
// for this one consumer.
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

// PredictionAttributes - the subset of MBTALive/MBTAModels.swift's
// PredictionResponse.Attributes this service's delay math actually reads.
type PredictionAttributes struct {
	ArrivalTime *string `json:"arrival_time"`
	DirectionID int     `json:"direction_id"`
}

func (r Resource) TripID() string {
	if r.Relationships.Trip == nil || r.Relationships.Trip.Data == nil {
		return ""
	}
	return r.Relationships.Trip.Data.ID
}

func (r Resource) StopID() string {
	if r.Relationships.Stop == nil || r.Relationships.Stop.Data == nil {
		return ""
	}
	return r.Relationships.Stop.Data.ID
}
