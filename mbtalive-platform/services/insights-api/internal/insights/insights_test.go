package insights

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"testing"
)

type fakeStore struct {
	perf      []RoutePerformance
	perfErr   error
	events    []DelayEvent
	eventsErr error
	lastRoute string
	lastLimit int
}

func (f *fakeStore) OnTimePerformance(ctx context.Context) ([]RoutePerformance, error) {
	return f.perf, f.perfErr
}

func (f *fakeStore) RecentDelayEvents(ctx context.Context, routeID string, limit int) ([]DelayEvent, error) {
	f.lastRoute = routeID
	f.lastLimit = limit
	return f.events, f.eventsErr
}

func newTestHandler(store *fakeStore) *http.ServeMux {
	h := NewHandler(store, slog.New(slog.NewTextHandler(io.Discard, nil)))
	mux := http.NewServeMux()
	h.Routes(mux)
	return mux
}

func TestOnTimePerformanceReturnsData(t *testing.T) {
	store := &fakeStore{perf: []RoutePerformance{{RouteID: "Red", OnTimePct: 0.92}}}
	mux := newTestHandler(store)

	req := httptest.NewRequest(http.MethodGet, "/v1/on-time-performance", nil)
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d", rec.Code)
	}
	var got []RoutePerformance
	if err := json.Unmarshal(rec.Body.Bytes(), &got); err != nil {
		t.Fatalf("failed to decode response: %v", err)
	}
	if len(got) != 1 || got[0].RouteID != "Red" || got[0].OnTimePct != 0.92 {
		t.Fatalf("unexpected response: %+v", got)
	}
}

func TestOnTimePerformanceEmptyResultIsEmptyArrayNotNull(t *testing.T) {
	store := &fakeStore{perf: nil}
	mux := newTestHandler(store)

	req := httptest.NewRequest(http.MethodGet, "/v1/on-time-performance", nil)
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, req)

	if rec.Body.String() != "[]\n" {
		t.Fatalf("expected empty JSON array, got %q", rec.Body.String())
	}
}

func TestOnTimePerformanceStoreErrorReturns500(t *testing.T) {
	store := &fakeStore{perfErr: errors.New("db down")}
	mux := newTestHandler(store)

	req := httptest.NewRequest(http.MethodGet, "/v1/on-time-performance", nil)
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, req)

	if rec.Code != http.StatusInternalServerError {
		t.Fatalf("expected 500, got %d", rec.Code)
	}
}

func TestRecentDelayEventsRequiresRouteID(t *testing.T) {
	store := &fakeStore{}
	mux := newTestHandler(store)

	req := httptest.NewRequest(http.MethodGet, "/v1/delay-events", nil)
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, req)

	if rec.Code != http.StatusBadRequest {
		t.Fatalf("expected 400 when route_id is missing, got %d", rec.Code)
	}
}

func TestRecentDelayEventsPassesRouteAndDefaultLimit(t *testing.T) {
	store := &fakeStore{events: []DelayEvent{{RouteID: "Orange", DelaySeconds: 300}}}
	mux := newTestHandler(store)

	req := httptest.NewRequest(http.MethodGet, "/v1/delay-events?route_id=Orange", nil)
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d", rec.Code)
	}
	if store.lastRoute != "Orange" {
		t.Fatalf("expected route Orange passed to store, got %q", store.lastRoute)
	}
	if store.lastLimit != defaultLimit {
		t.Fatalf("expected default limit %d, got %d", defaultLimit, store.lastLimit)
	}
}

func TestParseLimitDefaultsWhenMissing(t *testing.T) {
	if got := parseLimit(""); got != defaultLimit {
		t.Fatalf("expected default %d, got %d", defaultLimit, got)
	}
}

func TestParseLimitDefaultsWhenInvalid(t *testing.T) {
	if got := parseLimit("not-a-number"); got != defaultLimit {
		t.Fatalf("expected default %d, got %d", defaultLimit, got)
	}
}

func TestParseLimitDefaultsWhenNegativeOrZero(t *testing.T) {
	if got := parseLimit("0"); got != defaultLimit {
		t.Fatalf("expected default %d for 0, got %d", defaultLimit, got)
	}
	if got := parseLimit("-5"); got != defaultLimit {
		t.Fatalf("expected default %d for -5, got %d", defaultLimit, got)
	}
}

func TestParseLimitClampsToMax(t *testing.T) {
	if got := parseLimit("500"); got != maxLimit {
		t.Fatalf("expected clamp to %d, got %d", maxLimit, got)
	}
}

func TestParseLimitPassesThroughValidValue(t *testing.T) {
	if got := parseLimit("42"); got != 42 {
		t.Fatalf("expected 42, got %d", got)
	}
}
