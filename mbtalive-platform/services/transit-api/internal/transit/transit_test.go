package transit

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"mbtalive-platform/transit-api/internal/cache"
	"mbtalive-platform/transit-api/internal/mbta"
)

// fakeUpstream lets us exercise handlers with zero network - and count calls,
// which is how we prove caching works.
type fakeUpstream struct {
	arrivals  []mbta.Arrival
	err       error
	predCalls int
}

func (f *fakeUpstream) Predictions(_ context.Context, _, _ string) ([]mbta.Arrival, error) {
	f.predCalls++
	return f.arrivals, f.err
}
func (f *fakeUpstream) Schedules(_ context.Context, _, _ string) ([]mbta.Arrival, error) {
	return f.arrivals, f.err
}
func (f *fakeUpstream) Alerts(_ context.Context, _, _ string) ([]mbta.Alert, error) {
	return nil, f.err
}
func (f *fakeUpstream) Routes(_ context.Context) ([]mbta.Route, error)         { return nil, f.err }
func (f *fakeUpstream) Stops(_ context.Context, _ string) ([]mbta.Stop, error) { return nil, f.err }
func (f *fakeUpstream) AllStops(_ context.Context) ([]mbta.Stop, error)        { return nil, f.err }
func (f *fakeUpstream) RouteDirections(_ context.Context, _ string) ([]string, error) {
	return nil, f.err
}

func newHandler(up Upstream) *Handler {
	streamURL := func(stopID, routeID string) string { return "http://unused" }
	return NewHandler(up, streamURL, cache.New(), time.Minute, time.Minute, slog.New(slog.NewTextHandler(io.Discard, nil)))
}

func TestPredictionsRequiresStopID(t *testing.T) {
	rec := httptest.NewRecorder()
	newHandler(&fakeUpstream{}).predictions(rec, httptest.NewRequest(http.MethodGet, "/v1/predictions", nil))
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("want 400, got %d", rec.Code)
	}
}

func TestPredictionsUpstreamErrorIs502(t *testing.T) {
	rec := httptest.NewRecorder()
	newHandler(&fakeUpstream{err: errors.New("mbta down")}).
		predictions(rec, httptest.NewRequest(http.MethodGet, "/v1/predictions?stop_id=70239", nil))
	if rec.Code != http.StatusBadGateway {
		t.Fatalf("want 502, got %d", rec.Code)
	}
}

func TestPredictionsCachedAfterFirstCall(t *testing.T) {
	up := &fakeUpstream{arrivals: []mbta.Arrival{{RouteID: "Green-E", TripID: "t1", StopID: "70239", RealTime: true}}}
	h := newHandler(up)
	for i := 0; i < 3; i++ {
		rec := httptest.NewRecorder()
		h.predictions(rec, httptest.NewRequest(http.MethodGet, "/v1/predictions?stop_id=70239", nil))
		if rec.Code != http.StatusOK {
			t.Fatalf("call %d: want 200, got %d", i, rec.Code)
		}
	}
	if up.predCalls != 1 {
		t.Fatalf("expected upstream hit once (cached after), got %d", up.predCalls)
	}
}

func TestEmptyPredictionsSerializeAsArrayNotNull(t *testing.T) {
	rec := httptest.NewRecorder()
	newHandler(&fakeUpstream{arrivals: nil}).
		predictions(rec, httptest.NewRequest(http.MethodGet, "/v1/predictions?stop_id=70239", nil))
	var decoded []mbta.Arrival
	if err := json.Unmarshal(rec.Body.Bytes(), &decoded); err != nil {
		t.Fatalf("expected a JSON array, got %q (%v)", rec.Body.String(), err)
	}
}
