package ingest

import (
	"encoding/json"
	"testing"

	"mbtalive-platform/sink-writer/internal/wire"
)

func envelopeWithArrival(t *testing.T, evt wire.EventType, arrival *string, tripID, stopID string) wire.RawEnvelope {
	t.Helper()
	attrs, err := json.Marshal(wire.PredictionAttributes{ArrivalTime: arrival})
	if err != nil {
		t.Fatal(err)
	}
	res := &wire.RawResource{Attributes: attrs}
	if tripID != "" {
		res.Relationships.Trip = &wire.RelationshipRef{Data: &wire.ResourceRef{ID: tripID}}
	}
	if stopID != "" {
		res.Relationships.Stop = &wire.RelationshipRef{Data: &wire.ResourceRef{ID: stopID}}
	}
	return wire.RawEnvelope{EventType: evt, Resource: res}
}

func TestShouldRecordArrivalWithFullData(t *testing.T) {
	arrival := "2026-07-24T08:00:00Z"
	env := envelopeWithArrival(t, wire.EventUpdate, &arrival, "trip1", "stop1")

	trip, stop, ok := ShouldRecordArrival(env)
	if !ok || trip != "trip1" || stop != "stop1" {
		t.Fatalf("expected trip1/stop1/true, got %q/%q/%v", trip, stop, ok)
	}
}

func TestShouldRecordArrivalNoArrivalTime(t *testing.T) {
	env := envelopeWithArrival(t, wire.EventUpdate, nil, "trip1", "stop1")
	if _, _, ok := ShouldRecordArrival(env); ok {
		t.Fatal("expected false when arrival_time is absent (e.g. a departure-only record)")
	}
}

func TestShouldRecordArrivalMissingRelationships(t *testing.T) {
	arrival := "2026-07-24T08:00:00Z"
	env := envelopeWithArrival(t, wire.EventUpdate, &arrival, "", "stop1")
	if _, _, ok := ShouldRecordArrival(env); ok {
		t.Fatal("expected false when trip relationship is missing")
	}
}

func TestShouldRecordArrivalIgnoresRemove(t *testing.T) {
	env := wire.RawEnvelope{EventType: wire.EventRemove, Resource: nil}
	if _, _, ok := ShouldRecordArrival(env); ok {
		t.Fatal("expected false for remove events")
	}
}
