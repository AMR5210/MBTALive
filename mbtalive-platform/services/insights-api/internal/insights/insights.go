// Package insights holds this service's dependency-free core - the same
// "small core, thin I/O around it" shape used across the platform
// (delay-detector's Evaluate, sink-writer's ShouldRecordArrival, llm-gateway's
// PatternTracker). Handlers depend only on the Store interface, never on pgx
// directly, so they're testable with a fake store and no live Postgres
// connection.
package insights

import (
	"context"
	"encoding/json"
	"log/slog"
	"net/http"
	"strconv"
	"sync"
	"time"
)

type RoutePerformance struct {
	RouteID   string  `json:"route_id"`
	OnTimePct float64 `json:"on_time_pct"`
}

type DelayEvent struct {
	RouteID      string    `json:"route_id"`
	TripID       string    `json:"trip_id"`
	StopID       string    `json:"stop_id"`
	DirectionID  int       `json:"direction_id"`
	DelaySeconds int       `json:"delay_seconds"`
	Severity     string    `json:"severity"`
	Time         time.Time `json:"time"`
}

// Store is the read side this service depends on - narrow (two methods,
// matching the two endpoints) rather than a general-purpose repository
// interface.
type Store interface {
	OnTimePerformance(ctx context.Context) ([]RoutePerformance, error)
	RecentDelayEvents(ctx context.Context, routeID string, limit int) ([]DelayEvent, error)
}

type Handler struct {
	store  Store
	logger *slog.Logger

	// Optional Bedrock summarizer for /v1/insights-summary. nil = feature off
	// (endpoint returns 503, app omits the summary). Set via SetSummarizer.
	summarizer   Summarizer
	mu           sync.Mutex
	summaryCache map[string]cachedSummary
}

func NewHandler(store Store, logger *slog.Logger) *Handler {
	return &Handler{store: store, logger: logger, summaryCache: map[string]cachedSummary{}}
}

func (h *Handler) Routes(mux *http.ServeMux) {
	mux.HandleFunc("GET /v1/on-time-performance", h.onTimePerformance)
	mux.HandleFunc("GET /v1/delay-events", h.recentDelayEvents)
	mux.HandleFunc("GET /v1/insights-summary", h.insightsSummary)
}

func (h *Handler) onTimePerformance(w http.ResponseWriter, r *http.Request) {
	perf, err := h.store.OnTimePerformance(r.Context())
	if err != nil {
		h.logger.Error("on-time performance query failed", "err", err)
		writeError(w, http.StatusInternalServerError, "failed to load on-time performance")
		return
	}
	if perf == nil {
		perf = []RoutePerformance{} // never emit `null` for an empty result set
	}
	writeJSON(w, http.StatusOK, perf)
}

func (h *Handler) recentDelayEvents(w http.ResponseWriter, r *http.Request) {
	routeID := r.URL.Query().Get("route_id")
	if routeID == "" {
		writeError(w, http.StatusBadRequest, "route_id is required")
		return
	}
	limit := parseLimit(r.URL.Query().Get("limit"))

	events, err := h.store.RecentDelayEvents(r.Context(), routeID, limit)
	if err != nil {
		h.logger.Error("recent delay events query failed", "route", routeID, "err", err)
		writeError(w, http.StatusInternalServerError, "failed to load delay events")
		return
	}
	if events == nil {
		events = []DelayEvent{}
	}
	writeJSON(w, http.StatusOK, events)
}

const (
	defaultLimit = 20
	maxLimit     = 100
)

// parseLimit is a pure function - query-param validation unit-tested
// directly, same reasoning as keeping delay-detector's threshold math out of
// its Kafka-handling code.
func parseLimit(raw string) int {
	if raw == "" {
		return defaultLimit
	}
	n, err := strconv.Atoi(raw)
	if err != nil || n <= 0 {
		return defaultLimit
	}
	if n > maxLimit {
		return maxLimit
	}
	return n
}

func writeJSON(w http.ResponseWriter, status int, body any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(body)
}

func writeError(w http.ResponseWriter, status int, message string) {
	writeJSON(w, status, map[string]string{"error": message})
}
