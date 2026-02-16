package detector

import (
	"context"
	"encoding/json"
	"testing"
	"time"

	"mbtalive-platform/delay-detector/internal/wire"
)

type fakeSchedule map[string]time.Time

func (f fakeSchedule) ScheduledTime(ctx context.Context, tripID, stopID string) (time.Time, bool) {
	t, ok := f[tripID+"|"+stopID]
	return t, ok
}

func fixedNow(t time.Time) func() time.Time {
	return func() time.Time { return t }
}

func predictionEnvelope(t *testing.T, arrivalTime string, tripID, stopID, routeID string) wire.Envelope {
	t.Helper()
	attrs, err := json.Marshal(wire.PredictionAttributes{ArrivalTime: &arrivalTime, DirectionID: 0})
	if err != nil {
		t.Fatal(err)
	}
	return wire.Envelope{
		EventType: wire.EventUpdate,
		RouteID:   routeID,
		Resource: &wire.Resource{
			ID:         "pred-1",
			Attributes: attrs,
			Relationships: wire.Relationships{
				Trip: &wire.RelationshipRef{Data: &wire.ResourceRef{ID: tripID}},
				Stop: &wire.RelationshipRef{Data: &wire.ResourceRef{ID: stopID}},
			},
		},
	}
}

func TestEvaluateOnTimeProducesNoEvent(t *testing.T) {
	ctx := context.Background()
	scheduled := time.Date(2026, 7, 24, 8, 0, 0, 0, time.UTC)
	sched := fakeSchedule{"trip1|stop1": scheduled}
	env := predictionEnvelope(t, scheduled.Add(30*time.Second).Format(time.RFC3339), "trip1", "stop1", "Red")

	_, ok := Evaluate(ctx, env, sched, DefaultThresholds(), fixedNow(scheduled))
	if ok {
		t.Fatal("expected no delay event for a 30s difference, below the minor threshold")
	}
}

func TestEvaluateMinorDelay(t *testing.T) {
	ctx := context.Background()
	scheduled := time.Date(2026, 7, 24, 8, 0, 0, 0, time.UTC)
	sched := fakeSchedule{"trip1|stop1": scheduled}
	env := predictionEnvelope(t, scheduled.Add(4*time.Minute).Format(time.RFC3339), "trip1", "stop1", "Red")

	event, ok := Evaluate(ctx, env, sched, DefaultThresholds(), fixedNow(scheduled))
	if !ok {
		t.Fatal("expected a delay event for a 4 minute delay")
	}
	if event.Severity != wire.SeverityMinor {
		t.Fatalf("expected minor severity, got %s", event.Severity)
	}
	if event.DelaySeconds != 240 {
		t.Fatalf("expected 240s delay, got %d", event.DelaySeconds)
	}
	if event.RouteID != "Red" {
		t.Fatalf("expected route Red, got %s", event.RouteID)
	}
}

func TestEvaluateMajorDelay(t *testing.T) {
	ctx := context.Background()
	scheduled := time.Date(2026, 7, 24, 8, 0, 0, 0, time.UTC)
	sched := fakeSchedule{"trip1|stop1": scheduled}
	env := predictionEnvelope(t, scheduled.Add(9*time.Minute).Format(time.RFC3339), "trip1", "stop1", "Orange")

	event, ok := Evaluate(ctx, env, sched, DefaultThresholds(), fixedNow(scheduled))
	if !ok {
		t.Fatal("expected a delay event for a 9 minute delay")
	}
	if event.Severity != wire.SeverityMajor {
		t.Fatalf("expected major severity, got %s", event.Severity)
	}
}

func TestEvaluateEarlyTrainProducesNoEvent(t *testing.T) {
	ctx := context.Background()
	scheduled := time.Date(2026, 7, 24, 8, 0, 0, 0, time.UTC)
	sched := fakeSchedule{"trip1|stop1": scheduled}
	env := predictionEnvelope(t, scheduled.Add(-2*time.Minute).Format(time.RFC3339), "trip1", "stop1", "Red")

	_, ok := Evaluate(ctx, env, sched, DefaultThresholds(), fixedNow(scheduled))
	if ok {
		t.Fatal("expected no delay event for an early train")
	}
}

func TestEvaluateMissingScheduleProducesNoEvent(t *testing.T) {
	ctx := context.Background()
	scheduled := time.Date(2026, 7, 24, 8, 0, 0, 0, time.UTC)
	sched := fakeSchedule{} // empty - no cached schedule for this trip/stop
	env := predictionEnvelope(t, scheduled.Add(10*time.Minute).Format(time.RFC3339), "trip-unknown", "stop1", "Red")

	_, ok := Evaluate(ctx, env, sched, DefaultThresholds(), fixedNow(scheduled))
	if ok {
		t.Fatal("expected no delay event when there's no matching schedule entry")
	}
}

func TestEvaluateIgnoresRemoveEvents(t *testing.T) {
	ctx := context.Background()
	env := wire.Envelope{EventType: wire.EventRemove, Removed: &wire.RemoveRef{ID: "pred-1"}}
	_, ok := Evaluate(ctx, env, fakeSchedule{}, DefaultThresholds(), fixedNow(time.Now()))
	if ok {
		t.Fatal("expected no delay event for a remove event")
	}
}
