// Package ingest holds the small pure-function decisions sink-writer makes
// about raw envelopes, kept out of main.go so they're unit-testable without a
// live Kafka/Postgres/MinIO connection.
package ingest

import (
	"encoding/json"

	"mbtalive-platform/sink-writer/internal/wire"
)

// ShouldRecordArrival decides whether a raw prediction envelope represents a
// real observed arrival worth deduping into observed_arrivals - i.e. it has
// an actual arrival_time and identifiable trip/stop, and isn't a remove event.
func ShouldRecordArrival(env wire.RawEnvelope) (tripID, stopID string, ok bool) {
	if env.Resource == nil {
		return "", "", false
	}
	if env.EventType != wire.EventAdd && env.EventType != wire.EventUpdate && env.EventType != wire.EventReset {
		return "", "", false
	}

	var attrs wire.PredictionAttributes
	if err := json.Unmarshal(env.Resource.Attributes, &attrs); err != nil || attrs.ArrivalTime == nil {
		return "", "", false
	}

	tripID = env.Resource.TripID()
	stopID = env.Resource.StopID()
	if tripID == "" || stopID == "" {
		return "", "", false
	}
	return tripID, stopID, true
}
