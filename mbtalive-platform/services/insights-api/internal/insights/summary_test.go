package insights

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

type fakeSummarizer struct {
	text       string
	err        error
	calls      int
	lastPrompt string
}

func (f *fakeSummarizer) Generate(ctx context.Context, prompt string) (string, error) {
	f.calls++
	f.lastPrompt = prompt
	return f.text, f.err
}

func summaryHandler(store *fakeStore, sum Summarizer) *http.ServeMux {
	h := NewHandler(store, slog.New(slog.NewTextHandler(io.Discard, nil)))
	if sum != nil {
		h.SetSummarizer(sum)
	}
	mux := http.NewServeMux()
	h.Routes(mux)
	return mux
}

func doSummary(mux *http.ServeMux, route string) *httptest.ResponseRecorder {
	path := "/v1/insights-summary"
	if route != "" {
		path += "?route_id=" + route
	}
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, path, nil))
	return rec
}

func TestSummaryRequiresRouteID(t *testing.T) {
	mux := summaryHandler(&fakeStore{}, &fakeSummarizer{})
	if rec := doSummary(mux, ""); rec.Code != http.StatusBadRequest {
		t.Fatalf("want 400, got %d", rec.Code)
	}
}

func TestSummaryNoSummarizerReturns503(t *testing.T) {
	// Bedrock-only, not configured -> 503 -> the app omits the summary.
	mux := summaryHandler(&fakeStore{perf: []RoutePerformance{{RouteID: "Green-C", OnTimePct: 0.75}}}, nil)
	if rec := doSummary(mux, "Green-C"); rec.Code != http.StatusServiceUnavailable {
		t.Fatalf("want 503 when Bedrock off, got %d", rec.Code)
	}
}

func TestSummaryBedrockErrorReturns503(t *testing.T) {
	mux := summaryHandler(
		&fakeStore{perf: []RoutePerformance{{RouteID: "Green-C", OnTimePct: 0.75}}},
		&fakeSummarizer{err: errors.New("no aws credentials")},
	)
	if rec := doSummary(mux, "Green-C"); rec.Code != http.StatusServiceUnavailable {
		t.Fatalf("want 503 on bedrock failure, got %d", rec.Code)
	}
}

func TestSummarySuccessIsGrounded(t *testing.T) {
	sum := &fakeSummarizer{text: "Green Line C has run about 75% on-time this month."}
	store := &fakeStore{
		perf:   []RoutePerformance{{RouteID: "Green-C", OnTimePct: 0.75}},
		events: []DelayEvent{{RouteID: "Green-C", DelaySeconds: 480, Severity: "moderate"}},
	}
	mux := summaryHandler(store, sum)

	rec := doSummary(mux, "Green-C")
	if rec.Code != http.StatusOK {
		t.Fatalf("want 200, got %d", rec.Code)
	}
	var got RouteSummary
	if err := json.Unmarshal(rec.Body.Bytes(), &got); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if got.RouteID != "Green-C" || got.Summary == "" {
		t.Fatalf("unexpected response: %+v", got)
	}
	// The prompt must be grounded in the real figures, not free-form.
	if !strings.Contains(sum.lastPrompt, "75%") || !strings.Contains(sum.lastPrompt, "Green Line C") {
		t.Fatalf("prompt not grounded in facts: %q", sum.lastPrompt)
	}
}

func TestSummaryUnknownRouteReturns500(t *testing.T) {
	mux := summaryHandler(
		&fakeStore{perf: []RoutePerformance{{RouteID: "Red", OnTimePct: 0.9}}},
		&fakeSummarizer{text: "x"},
	)
	if rec := doSummary(mux, "Green-C"); rec.Code != http.StatusInternalServerError {
		t.Fatalf("want 500 for a route with no data, got %d", rec.Code)
	}
}

func TestSummaryIsCached(t *testing.T) {
	sum := &fakeSummarizer{text: "cached"}
	mux := summaryHandler(&fakeStore{perf: []RoutePerformance{{RouteID: "Green-C", OnTimePct: 0.75}}}, sum)
	doSummary(mux, "Green-C")
	doSummary(mux, "Green-C")
	if sum.calls != 1 {
		t.Fatalf("expected 1 Bedrock call (second served from cache), got %d", sum.calls)
	}
}
