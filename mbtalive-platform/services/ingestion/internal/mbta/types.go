// Package mbta models the subset of the MBTA V3 JSON:API resources this
// service streams and republishes. Mirrors the shapes already validated in
// the iOS app's MBTAModels.swift, translated to Go's JSON:API conventions.
package mbta

import "encoding/json"

// Resource is the generic JSON:API envelope MBTA wraps every object in.
type Resource struct {
	ID            string          `json:"id"`
	Type          string          `json:"type"`
	Attributes    json.RawMessage `json:"attributes"`
	Relationships Relationships   `json:"relationships"`
}

type Relationships struct {
	Route   *RelationshipRef `json:"route,omitempty"`
	Trip    *RelationshipRef `json:"trip,omitempty"`
	Stop    *RelationshipRef `json:"stop,omitempty"`
	Vehicle *RelationshipRef `json:"vehicle,omitempty"`
}

type RelationshipRef struct {
	Data *ResourceRef `json:"data"`
}

type ResourceRef struct {
	ID   string `json:"id"`
	Type string `json:"type"`
}

// RouteID returns the related route's ID, or "" if absent - used as the Kafka
// partition key so all events for a route land on the same partition.
func (r Resource) RouteID() string {
	if r.Relationships.Route == nil || r.Relationships.Route.Data == nil {
		return ""
	}
	return r.Relationships.Route.Data.ID
}

// PredictionAttributes - see MBTALive/MBTAModels.swift PredictionResponse.Attributes.
type PredictionAttributes struct {
	ArrivalTime          *string `json:"arrival_time"`
	DepartureTime        *string `json:"departure_time"`
	DirectionID          int     `json:"direction_id"`
	StopSequence         *int    `json:"stop_sequence"`
	ScheduleRelationship *string `json:"schedule_relationship"`
	Status               *string `json:"status"`
}

// VehicleAttributes - see MBTALive/MBTAModels.swift VehicleResponse.Attributes.
type VehicleAttributes struct {
	Latitude            float64 `json:"latitude"`
	Longitude           float64 `json:"longitude"`
	CurrentStatus       string  `json:"current_status"`
	CurrentStopSequence *int    `json:"current_stop_sequence"`
	DirectionID         int     `json:"direction_id"`
	UpdatedAt           string  `json:"updated_at"`
}

// AlertAttributes - see MBTALive/MBTAModels.swift AlertResponse.Attributes.
type AlertAttributes struct {
	Header         string           `json:"header"`
	ShortHeader    string           `json:"short_header"`
	Description    *string          `json:"description"`
	Effect         string           `json:"effect"`
	Cause          string           `json:"cause"`
	Severity       int              `json:"severity"`
	CreatedAt      string           `json:"created_at"`
	UpdatedAt      string           `json:"updated_at"`
	InformedEntity []InformedEntity `json:"informed_entity,omitempty"`
}

type InformedEntity struct {
	RouteID    *string  `json:"route,omitempty"`
	StopID     *string  `json:"stop,omitempty"`
	Activities []string `json:"activities,omitempty"`
}

// RemoveRef is the shape MBTA sends for SSE "remove" events - just an id/type
// reference, no attributes.
type RemoveRef struct {
	ID   string `json:"id"`
	Type string `json:"type"`
}
