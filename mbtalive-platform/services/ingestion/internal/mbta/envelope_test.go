package mbta

import "testing"

func TestRouteKeyForAlertUsesFirstInformedRoute(t *testing.T) {
	green := "Green-B"
	attrs := AlertAttributes{
		InformedEntity: []InformedEntity{
			{RouteID: nil},
			{RouteID: &green},
		},
	}
	if got := RouteKeyForAlert(attrs); got != "Green-B" {
		t.Fatalf("expected Green-B, got %q", got)
	}
}

func TestRouteKeyForAlertFallsBackToUnrouted(t *testing.T) {
	attrs := AlertAttributes{InformedEntity: nil}
	if got := RouteKeyForAlert(attrs); got != "unrouted" {
		t.Fatalf("expected unrouted, got %q", got)
	}
}
