package registry

import (
	"encoding/json"
	"testing"
	"time"

	"mbtalive-platform/apns-pusher/internal/liveactivity/wire"
)

func addEnvelope(t *testing.T, id, stopID, routeID string, directionID int, arrival time.Time) wire.Envelope {
	t.Helper()
	at := arrival.Format(time.RFC3339)
	attrs, err := json.Marshal(wire.PredictionAttributes{ArrivalTime: &at, DirectionID: directionID})
	if err != nil {
		t.Fatalf("marshal attrs: %v", err)
	}
	return wire.Envelope{
		EventType: wire.EventAdd,
		RouteID:   routeID,
		Resource: &wire.Resource{
			ID:         id,
			Type:       "prediction",
			Attributes: attrs,
			Relationships: wire.Relationships{
				Stop: &wire.RelationshipRef{Data: &wire.ResourceRef{ID: stopID}},
			},
		},
	}
}

func TestSnapshotBuildsSortedArrivals(t *testing.T) {
	now := time.Now()
	r := New()
	r.Register(Registration{
		ActivityID: "a1", PushToken: "tok", StopID: "s1",
		RouteName: "Green Line C", DestinationLabel: "Cleveland Circle",
		DirectionID: -1, StaleAfterSeconds: 300,
	})

	// Out of order - Snapshot must sort by arrival time.
	r.Apply(addEnvelope(t, "p2", "s1", "Green-C", 0, now.Add(12*time.Minute)))
	r.Apply(addEnvelope(t, "p1", "s1", "Green-C", 0, now.Add(4*time.Minute)))
	r.Apply(addEnvelope(t, "p3", "s1", "Green-C", 0, now.Add(20*time.Minute)))
	// A fourth train - beyond the 3-arrival cap.
	r.Apply(addEnvelope(t, "p4", "s1", "Green-C", 0, now.Add(30*time.Minute)))
	// A prediction for a different stop must not leak in.
	r.Apply(addEnvelope(t, "p5", "other", "Green-C", 0, now.Add(1*time.Minute)))

	pushes := r.Snapshot(now)
	if len(pushes) != 1 {
		t.Fatalf("want 1 push, got %d", len(pushes))
	}
	arr := pushes[0].State.Arrivals
	if len(arr) != 3 {
		t.Fatalf("want 3 arrivals (capped), got %d", len(arr))
	}
	if arr[0].MinutesUntil != 4 || arr[1].MinutesUntil != 12 || arr[2].MinutesUntil != 20 {
		t.Fatalf("arrivals not sorted/rounded: %+v", arr)
	}
	if arr[0].Destination != "Cleveland Circle" {
		t.Fatalf("want destination label, got %q", arr[0].Destination)
	}
	if !arr[0].IsRealTime {
		t.Fatalf("prediction-sourced arrival should be real-time")
	}
}

func TestDirectionFilter(t *testing.T) {
	now := time.Now()
	r := New()
	r.Register(Registration{ActivityID: "a1", PushToken: "t", StopID: "s1", DirectionID: 1})

	r.Apply(addEnvelope(t, "p1", "s1", "Red", 0, now.Add(3*time.Minute))) // wrong direction
	r.Apply(addEnvelope(t, "p2", "s1", "Red", 1, now.Add(5*time.Minute))) // matches

	arr := r.Snapshot(now)[0].State.Arrivals
	if len(arr) != 1 || arr[0].MinutesUntil != 5 {
		t.Fatalf("direction filter failed: %+v", arr)
	}
}

func TestRemoveAndPastArrivalsDropped(t *testing.T) {
	now := time.Now()
	r := New()
	r.Register(Registration{ActivityID: "a1", PushToken: "t", StopID: "s1", DirectionID: -1})

	r.Apply(addEnvelope(t, "p1", "s1", "Red", 0, now.Add(5*time.Minute)))
	r.Apply(addEnvelope(t, "p2", "s1", "Red", 0, now.Add(-2*time.Minute))) // already departed

	if got := len(r.Snapshot(now)[0].State.Arrivals); got != 1 {
		t.Fatalf("past arrival should be dropped, got %d arrivals", got)
	}

	r.Apply(wire.Envelope{EventType: wire.EventRemove, Removed: &wire.RemoveRef{ID: "p1"}})
	if got := len(r.Snapshot(now)[0].State.Arrivals); got != 0 {
		t.Fatalf("removed prediction should be gone, got %d arrivals", got)
	}
}

func TestDeregister(t *testing.T) {
	r := New()
	r.Register(Registration{ActivityID: "a1", PushToken: "t", StopID: "s1"})
	if !r.Deregister("a1") {
		t.Fatal("Deregister should report the activity existed")
	}
	if r.Deregister("a1") {
		t.Fatal("second Deregister should report it was gone")
	}
	if r.RegistrationCount() != 0 {
		t.Fatalf("want 0 registrations, got %d", r.RegistrationCount())
	}
}

func TestContentStateJSONShapeMatchesClient(t *testing.T) {
	// The APNs content-state must use exactly these keys / epoch-seconds dates
	// so the client's ContentState Codable decodes it.
	cs := ContentState{
		Arrivals:  []LiveArrival{{Destination: "Ashmont", MinutesUntil: 2, ArrivalTime: 1690000000, IsRealTime: true}},
		UpdatedAt: 1690000123,
	}
	b, err := json.Marshal(cs)
	if err != nil {
		t.Fatal(err)
	}
	want := `{"arrivals":[{"destination":"Ashmont","minutesUntil":2,"arrivalTime":1690000000,"isRealTime":true}],"updatedAt":1690000123}`
	if string(b) != want {
		t.Fatalf("content-state JSON drifted from client contract:\n got: %s\nwant: %s", b, want)
	}
}
