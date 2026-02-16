package hotcache

import (
	"testing"
	"time"

	"mbtalive-platform/transit-api/internal/mbta"
)

func future(mins int) string {
	return time.Now().Add(time.Duration(mins) * time.Minute).Format(time.RFC3339)
}
func past(mins int) string {
	return time.Now().Add(-time.Duration(mins) * time.Minute).Format(time.RFC3339)
}

func arr(id, route, stop, when string) mbta.Arrival {
	return mbta.Arrival{ID: id, RouteID: route, StopID: stop, ArrivalTime: when, RealTime: true}
}

// The app queries parent stations ("place-nuniv") but predictions carry child
// stops ("70239") - the store must index under both so parent queries hit.
func TestParentStationIndexing(t *testing.T) {
	s := NewStore(map[string]string{"70239": "place-nuniv"})
	s.upsert(arr("p1", "Green-E", "70239", future(5)))

	if _, ok := s.Predictions("70239", ""); !ok {
		t.Fatal("child-stop query should hit")
	}
	got, ok := s.Predictions("place-nuniv", "")
	if !ok || len(got) != 1 {
		t.Fatalf("parent-station query should hit with 1 arrival, got ok=%v n=%d", ok, len(got))
	}
}

func TestMissReturnsFalse(t *testing.T) {
	s := NewStore(nil)
	if _, ok := s.Predictions("place-unknown", ""); ok {
		t.Fatal("unknown stop must miss so the handler falls back to the proxy")
	}
}

func TestRouteFilterAndOrdering(t *testing.T) {
	s := NewStore(nil)
	s.upsert(arr("p2", "Orange", "70239", future(9)))
	s.upsert(arr("p1", "Green-E", "70239", future(3)))
	s.upsert(arr("p3", "Green-E", "70239", future(6)))

	all, _ := s.Predictions("70239", "")
	if len(all) != 3 || all[0].ID != "p1" || all[2].ID != "p2" {
		t.Fatalf("expected 3 sorted by time (p1,p3,p2), got %d %+v", len(all), all)
	}
	green, _ := s.Predictions("70239", "Green-E")
	if len(green) != 2 {
		t.Fatalf("route filter: expected 2 Green-E, got %d", len(green))
	}
}

func TestPastArrivalsExcludedAndRemove(t *testing.T) {
	s := NewStore(nil)
	s.upsert(arr("old", "Green-E", "70239", past(10)))
	s.upsert(arr("new", "Green-E", "70239", future(4)))

	got, ok := s.Predictions("70239", "")
	if !ok || len(got) != 1 || got[0].ID != "new" {
		t.Fatalf("past arrival should be filtered out, got %+v", got)
	}

	s.remove("new")
	if _, ok := s.Predictions("70239", ""); ok {
		t.Fatal("stop should miss after its only prediction is removed")
	}
}
