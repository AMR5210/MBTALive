package wire

import "time"

type Severity string

const (
	SeverityMinor Severity = "minor"
	SeverityMajor Severity = "major"
)

// DelayEvent is published to mbta-delay-events. Consumed by sink-writer
// (persists to Postgres/TimescaleDB for the Insights tab) and by
// llm-gateway's notification path (watches for a run of these on the same
// route/direction and asks Bedrock to explain it in plain English).
type DelayEvent struct {
	RouteID       string    `json:"route_id"`
	TripID        string    `json:"trip_id"`
	StopID        string    `json:"stop_id"`
	DirectionID   int       `json:"direction_id"`
	ScheduledTime time.Time `json:"scheduled_time"`
	PredictedTime time.Time `json:"predicted_time"`
	DelaySeconds  int       `json:"delay_seconds"`
	Severity      Severity  `json:"severity"`
	DetectedAt    time.Time `json:"detected_at"`
	// IngestedAt is carried forward from the originating prediction's
	// envelope (ingestion service), not set here - it's what lets sink-writer
	// and llm-gateway compute true end-to-end latency from the original MBTA
	// event, not just from when this service saw it.
	IngestedAt time.Time `json:"ingested_at"`
}
