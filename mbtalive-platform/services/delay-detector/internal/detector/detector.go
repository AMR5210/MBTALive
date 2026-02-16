// Package detector contains the delay math: given a live prediction and a
// scheduled time, decide whether a delay-event is worth publishing. Pure
// functions against a small interface, so the logic tests without a live
// Kafka or MBTA connection.
package detector

import (
	"context"
	"encoding/json"
	"time"

	"mbtalive-platform/delay-detector/internal/wire"
)

type Thresholds struct {
	MinorSeconds int // delay at/above this is worth recording
	MajorSeconds int // delay at/above this is worth an urgent notification
}

func DefaultThresholds() Thresholds {
	return Thresholds{MinorSeconds: 180, MajorSeconds: 480} // 3min / 8min
}

// ScheduleLookup takes a context because the real implementation
// (internal/schedule) is Redis-backed, not an in-memory map: Redis calls need
// to participate in request cancellation and (via the context carrying the
// OTel span) the same trace ingestion started, like every other I/O call in
// this platform.
type ScheduleLookup interface {
	ScheduledTime(ctx context.Context, tripID, stopID string) (time.Time, bool)
}

// Evaluate returns (event, true) if the prediction represents a delay worth
// publishing, or (nil, false) if it's on time, early, or has no matching
// schedule entry yet (e.g. an added trip not in today's published timetable).
func Evaluate(ctx context.Context, env wire.Envelope, lookup ScheduleLookup, thresholds Thresholds, now func() time.Time) (*wire.DelayEvent, bool) {
	if env.Resource == nil {
		return nil, false
	}
	if env.EventType != wire.EventAdd && env.EventType != wire.EventUpdate && env.EventType != wire.EventReset {
		return nil, false
	}

	var attrs wire.PredictionAttributes
	if err := json.Unmarshal(env.Resource.Attributes, &attrs); err != nil || attrs.ArrivalTime == nil {
		return nil, false
	}

	predicted, err := time.Parse(time.RFC3339, *attrs.ArrivalTime)
	if err != nil {
		return nil, false
	}

	tripID := env.Resource.TripID()
	stopID := env.Resource.StopID()
	if tripID == "" || stopID == "" {
		return nil, false
	}

	scheduled, ok := lookup.ScheduledTime(ctx, tripID, stopID)
	if !ok {
		return nil, false
	}

	delaySeconds := int(predicted.Sub(scheduled).Seconds())
	if delaySeconds < thresholds.MinorSeconds {
		return nil, false // on time, early, or not delayed enough to matter
	}

	severity := wire.SeverityMinor
	if delaySeconds >= thresholds.MajorSeconds {
		severity = wire.SeverityMajor
	}

	return &wire.DelayEvent{
		RouteID:       env.RouteID,
		TripID:        tripID,
		StopID:        stopID,
		DirectionID:   attrs.DirectionID,
		ScheduledTime: scheduled,
		PredictedTime: predicted,
		DelaySeconds:  delaySeconds,
		Severity:      severity,
		DetectedAt:    now(),
		IngestedAt:    env.IngestedAt,
	}, true
}
