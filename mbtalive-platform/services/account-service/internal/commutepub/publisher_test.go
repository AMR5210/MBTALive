package commutepub

import (
	"encoding/json"
	"testing"
	"time"

	"mbtalive-platform/account-service/internal/account"
)

// TestMarshalUpsertWireContract pins the JSON shape commute-notifier's
// app/wire.py:parse_commute_message consumes. If a field name here drifts, the
// notifier silently stops matching - this test is the guard against that.
func TestMarshalUpsertWireContract(t *testing.T) {
	c := account.Commute{
		ID:                  "c1",
		RouteID:             "Green-E",
		RouteName:           "Green Line E",
		StopID:              "place-nuniv",
		StopName:            "Northeastern University",
		DirectionID:         0,
		DirectionName:       "Medford/Tufts",
		ArrivalHour:         8,
		ArrivalMinute:       45,
		TotalTravelMinutes:  40,
		NotifyMinutesBefore: 10,
		ActiveDays:          []int{1, 2, 3, 4, 5},
		IsEnabled:           true,
	}

	raw, err := marshalUpsert("u1", c, time.Unix(0, 0).UTC())
	if err != nil {
		t.Fatalf("marshalUpsert: %v", err)
	}

	var envelope map[string]any
	if err := json.Unmarshal(raw, &envelope); err != nil {
		t.Fatalf("result is not valid JSON: %v", err)
	}
	if envelope["event_type"] != "upsert" {
		t.Errorf("event_type = %v, want upsert", envelope["event_type"])
	}

	commute, ok := envelope["commute"].(map[string]any)
	if !ok {
		t.Fatalf("commute is not an object: %T", envelope["commute"])
	}

	// Every key the notifier's _parse_commute reads must be present.
	for _, key := range []string{
		"id", "user_id", "route_id", "route_name", "stop_id", "stop_name",
		"direction_id", "direction_name", "arrival_hour", "arrival_minute",
		"total_travel_minutes", "notify_minutes_before", "active_days", "is_enabled",
	} {
		if _, present := commute[key]; !present {
			t.Errorf("missing wire field %q", key)
		}
	}

	if commute["user_id"] != "u1" {
		t.Errorf("user_id = %v, want u1", commute["user_id"])
	}
	if commute["route_id"] != "Green-E" {
		t.Errorf("route_id = %v, want Green-E", commute["route_id"])
	}
	days, ok := commute["active_days"].([]any)
	if !ok || len(days) != 5 {
		t.Errorf("active_days = %v, want 5 elements", commute["active_days"])
	}
}
