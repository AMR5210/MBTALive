package mbta

import (
	"encoding/json"
	"time"
)

// Envelope is what actually gets published to Kafka - the raw MBTA resource
// plus the metadata downstream consumers need without re-parsing JSON:API
// relationships. IngestedAt is the timestamp the end-to-end latency SLO
// dashboard measures from.
type Envelope struct {
	EventType  EventType  `json:"event_type"`
	RouteID    string     `json:"route_id"`
	Resource   *Resource  `json:"resource,omitempty"`
	Removed    *RemoveRef `json:"removed,omitempty"`
	IngestedAt time.Time  `json:"ingested_at"`
}

func (e Envelope) Marshal() ([]byte, error) {
	return json.Marshal(e)
}

// RouteKeyForAlert extracts a route ID from an alert's informed_entity list -
// alerts don't carry a top-level `route` relationship the way predictions and
// vehicles do, so the routing key has to come out of the attributes instead.
// Falls back to "unrouted" (e.g. system-wide alerts) rather than dropping the
// event.
func RouteKeyForAlert(attrs AlertAttributes) string {
	for _, e := range attrs.InformedEntity {
		if e.RouteID != nil && *e.RouteID != "" {
			return *e.RouteID
		}
	}
	return "unrouted"
}
