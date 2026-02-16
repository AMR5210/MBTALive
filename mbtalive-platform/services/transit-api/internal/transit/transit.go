// Package transit holds transit-api's HTTP handlers - the platform's edge for
// live MBTA data. Same "thin I/O around a narrow dependency" shape as
// insights-api: the handler depends only on the Upstream interface and a
// cache, so it's testable with a fake upstream and no network.
package transit

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"log/slog"
	"net/http"
	"strconv"
	"strings"
	"time"

	"mbtalive-platform/transit-api/internal/cache"
	"mbtalive-platform/transit-api/internal/hotcache"
	"mbtalive-platform/transit-api/internal/mbta"
)

// staticCacheTTL is for reference data (routes, all stops) that changes on the
// order of weeks - cache it hard.
const staticCacheTTL = time.Hour

// Upstream is the narrow slice of the MBTA client this service needs - an
// interface so handlers can be unit-tested with a fake.
type Upstream interface {
	Predictions(ctx context.Context, stopID, routeID string) ([]mbta.Arrival, error)
	Schedules(ctx context.Context, stopID, routeID string) ([]mbta.Arrival, error)
	Alerts(ctx context.Context, stopID, routeID string) ([]mbta.Alert, error)
	Routes(ctx context.Context) ([]mbta.Route, error)
	Stops(ctx context.Context, routeID string) ([]mbta.Stop, error)
	AllStops(ctx context.Context) ([]mbta.Stop, error)
	RouteDirections(ctx context.Context, routeID string) ([]string, error)
}

type Handler struct {
	upstream       Upstream
	streamURL      func(stopID, routeID string) string
	streamHTTP     *http.Client
	cache          *cache.Cache
	predictionsTTL time.Duration
	alertsTTL      time.Duration
	logger         *slog.Logger

	// Optional live index fed by the ingestion Kafka stream. nil = disabled,
	// in which case /v1/predictions always proxies MBTA (see SetHotStore).
	hot *hotcache.Store
}

// SetHotStore enables serving /v1/predictions from the Kafka-fed hot cache,
// falling back to the MBTA proxy on a miss. Wired after construction so
// NewHandler's signature stays free of it.
func (h *Handler) SetHotStore(store *hotcache.Store) { h.hot = store }

func NewHandler(
	upstream Upstream,
	streamURL func(stopID, routeID string) string,
	c *cache.Cache,
	predictionsTTL, alertsTTL time.Duration,
	logger *slog.Logger,
) *Handler {
	return &Handler{
		upstream:       upstream,
		streamURL:      streamURL,
		streamHTTP:     &http.Client{}, // no timeout - SSE connections are long-lived
		cache:          c,
		predictionsTTL: predictionsTTL,
		alertsTTL:      alertsTTL,
		logger:         logger,
	}
}

func (h *Handler) Routes(mux *http.ServeMux) {
	mux.HandleFunc("GET /v1/predictions", h.predictions)
	mux.HandleFunc("GET /v1/predictions/stream", h.predictionsStream)
	mux.HandleFunc("GET /v1/schedules", h.schedules)
	mux.HandleFunc("GET /v1/alerts", h.alerts)
	mux.HandleFunc("GET /v1/routes", h.routes)
	mux.HandleFunc("GET /v1/stops", h.stops)
	mux.HandleFunc("GET /v1/route-directions", h.routeDirections)
}

func (h *Handler) predictions(w http.ResponseWriter, r *http.Request) {
	stopID := r.URL.Query().Get("stop_id")
	if stopID == "" {
		writeError(w, http.StatusBadRequest, "stop_id is required")
		return
	}
	routeID := r.URL.Query().Get("route_id")

	// Serve from the Kafka-fed hot cache when it has data for this stop;
	// otherwise fall through to the (cached) MBTA proxy below.
	if h.hot != nil {
		if arrivals, ok := h.hot.Predictions(stopID, routeID); ok {
			if arrivals == nil {
				arrivals = []mbta.Arrival{}
			}
			writeJSON(w, http.StatusOK, arrivals)
			return
		}
	}

	key := "pred|" + stopID + "|" + routeID
	if cached, ok := h.cache.Get(key); ok {
		writeJSON(w, http.StatusOK, cached)
		return
	}
	arrivals, err := h.upstream.Predictions(r.Context(), stopID, routeID)
	if err != nil {
		// Bound the tail: on an upstream error/timeout, serve the last cached
		// value (even if expired) instead of failing. Only 502 with nothing at all.
		if stale, ok := h.cache.GetStale(key); ok {
			h.logger.Warn("mbta predictions failed; serving stale cache", "stop", stopID, "route", routeID, "err", err)
			writeJSON(w, http.StatusOK, stale)
			return
		}
		h.logger.Error("mbta predictions failed", "stop", stopID, "route", routeID, "err", err)
		writeError(w, http.StatusBadGateway, "upstream unavailable")
		return
	}
	if arrivals == nil {
		arrivals = []mbta.Arrival{}
	}
	h.cache.Set(key, arrivals, h.predictionsTTL)
	writeJSON(w, http.StatusOK, arrivals)
}

func (h *Handler) schedules(w http.ResponseWriter, r *http.Request) {
	stopID := r.URL.Query().Get("stop_id")
	if stopID == "" {
		writeError(w, http.StatusBadRequest, "stop_id is required")
		return
	}
	routeID := r.URL.Query().Get("route_id")

	key := "sched|" + stopID + "|" + routeID
	if cached, ok := h.cache.Get(key); ok {
		writeJSON(w, http.StatusOK, cached)
		return
	}
	arrivals, err := h.upstream.Schedules(r.Context(), stopID, routeID)
	if err != nil {
		h.logger.Error("mbta schedules failed", "stop", stopID, "route", routeID, "err", err)
		writeError(w, http.StatusBadGateway, "upstream unavailable")
		return
	}
	if arrivals == nil {
		arrivals = []mbta.Arrival{}
	}
	h.cache.Set(key, arrivals, h.alertsTTL)
	writeJSON(w, http.StatusOK, arrivals)
}

func (h *Handler) alerts(w http.ResponseWriter, r *http.Request) {
	stopID := r.URL.Query().Get("stop_id")
	if stopID == "" {
		writeError(w, http.StatusBadRequest, "stop_id is required")
		return
	}
	routeID := r.URL.Query().Get("route_id")

	key := "alert|" + stopID + "|" + routeID
	if cached, ok := h.cache.Get(key); ok {
		writeJSON(w, http.StatusOK, cached)
		return
	}
	alerts, err := h.upstream.Alerts(r.Context(), stopID, routeID)
	if err != nil {
		h.logger.Error("mbta alerts failed", "stop", stopID, "route", routeID, "err", err)
		writeError(w, http.StatusBadGateway, "upstream unavailable")
		return
	}
	if alerts == nil {
		alerts = []mbta.Alert{}
	}
	h.cache.Set(key, alerts, h.alertsTTL)
	writeJSON(w, http.StatusOK, alerts)
}

func (h *Handler) routes(w http.ResponseWriter, r *http.Request) {
	const key = "routes"
	if cached, ok := h.cache.Get(key); ok {
		writeJSON(w, http.StatusOK, cached)
		return
	}
	routes, err := h.upstream.Routes(r.Context())
	if err != nil {
		h.logger.Error("mbta routes failed", "err", err)
		writeError(w, http.StatusBadGateway, "upstream unavailable")
		return
	}
	if routes == nil {
		routes = []mbta.Route{}
	}
	h.cache.Set(key, routes, staticCacheTTL)
	writeJSON(w, http.StatusOK, routes)
}

func (h *Handler) stops(w http.ResponseWriter, r *http.Request) {
	routeID := r.URL.Query().Get("route_id")

	// No route_id => all subway stops (nearest-stop / search).
	key := "stops|" + routeID
	if cached, ok := h.cache.Get(key); ok {
		writeJSON(w, http.StatusOK, cached)
		return
	}

	var (
		stops []mbta.Stop
		err   error
	)
	if routeID == "" {
		stops, err = h.upstream.AllStops(r.Context())
	} else {
		stops, err = h.upstream.Stops(r.Context(), routeID)
	}
	if err != nil {
		h.logger.Error("mbta stops failed", "route", routeID, "err", err)
		writeError(w, http.StatusBadGateway, "upstream unavailable")
		return
	}
	if stops == nil {
		stops = []mbta.Stop{}
	}
	h.cache.Set(key, stops, staticCacheTTL)
	writeJSON(w, http.StatusOK, stops)
}

// predictionsStream reshapes MBTA's SSE prediction stream into transit-api's
// own /v1 events: it opens the upstream stream (key injected server-side),
// parses each SSE frame, and re-emits owned events - so the app depends on our
// contract for the live path too, not MBTA's JSON:API shape:
//
//	event: reset   data: [ <Arrival>, ... ]   (predictions only)
//	event: add     data: <Arrival>
//	event: update  data: <Arrival>
//	event: remove  data: {"id": "<prediction id>"}
//
// Not cached - it's a live stream.
func (h *Handler) predictionsStream(w http.ResponseWriter, r *http.Request) {
	stopID := r.URL.Query().Get("stop_id")
	if stopID == "" {
		writeError(w, http.StatusBadRequest, "stop_id is required")
		return
	}
	routeID := r.URL.Query().Get("route_id")

	flusher, ok := w.(http.Flusher)
	if !ok {
		writeError(w, http.StatusInternalServerError, "streaming unsupported")
		return
	}

	upstreamReq, err := http.NewRequestWithContext(r.Context(), http.MethodGet, h.streamURL(stopID, routeID), nil)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "bad stream request")
		return
	}
	upstreamReq.Header.Set("Accept", "text/event-stream")

	resp, err := h.streamHTTP.Do(upstreamReq)
	if err != nil {
		h.logger.Error("mbta stream open failed", "stop", stopID, "route", routeID, "err", err)
		writeError(w, http.StatusBadGateway, "upstream stream unavailable")
		return
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		writeError(w, http.StatusBadGateway, "upstream stream unavailable")
		return
	}

	w.Header().Set("Content-Type", "text/event-stream")
	w.Header().Set("Cache-Control", "no-cache")
	w.Header().Set("Connection", "keep-alive")
	w.WriteHeader(http.StatusOK)
	flusher.Flush()

	// Parse MBTA SSE frames (blank-line separated) and transform each into an
	// owned /v1 event. A reset payload can be large, so grow the scanner buffer.
	scanner := bufio.NewScanner(resp.Body)
	scanner.Buffer(make([]byte, 0, 64*1024), 4*1024*1024)

	// One mapper per connection: it remembers trip headsigns across frames so
	// predictions whose own trip_headsign is null still resolve a destination.
	mapper := mbta.NewStreamMapper()

	var eventType string
	var dataLines []string

	emit := func() bool {
		defer func() { eventType = ""; dataLines = nil }()
		if eventType == "" || len(dataLines) == 0 {
			return true
		}
		data := strings.Join(dataLines, "\n")
		var out []byte
		switch eventType {
		case "reset":
			arrivals, err := mapper.Reset([]byte(data))
			if err != nil {
				h.logger.Info("stream reset transform skipped", "err", err)
				return true
			}
			out, _ = json.Marshal(arrivals)
		case "add", "update":
			a, ok, err := mapper.Resource([]byte(data))
			if err != nil || !ok {
				return true
			}
			out, _ = json.Marshal(a)
		case "remove":
			id := extractRemoveID(data)
			if id == "" {
				return true
			}
			out = []byte(`{"id":` + strconv.Quote(id) + `}`)
		default:
			return true // ignore unknown MBTA event types
		}
		if _, werr := fmt.Fprintf(w, "event: %s\ndata: %s\n\n", eventType, out); werr != nil {
			return false // client went away
		}
		flusher.Flush()
		return true
	}

	for scanner.Scan() {
		line := scanner.Text()
		switch {
		case line == "":
			if !emit() {
				return
			}
		case strings.HasPrefix(line, "event:"):
			eventType = strings.TrimSpace(line[len("event:"):])
		case strings.HasPrefix(line, "data:"):
			dataLines = append(dataLines, strings.TrimSpace(line[len("data:"):]))
		}
	}
	emit() // trailing frame, if any
}

// extractRemoveID pulls the prediction id out of an MBTA `remove` payload,
// which is either a JSON object with an "id", a bare JSON string, or a raw id.
func extractRemoveID(data string) string {
	var obj struct {
		ID string `json:"id"`
	}
	if err := json.Unmarshal([]byte(data), &obj); err == nil && obj.ID != "" {
		return obj.ID
	}
	var s string
	if err := json.Unmarshal([]byte(data), &s); err == nil && s != "" {
		return s
	}
	return strings.Trim(strings.TrimSpace(data), `"`)
}

func (h *Handler) routeDirections(w http.ResponseWriter, r *http.Request) {
	routeID := r.URL.Query().Get("route_id")
	if routeID == "" {
		writeError(w, http.StatusBadRequest, "route_id is required")
		return
	}
	key := "routedir|" + routeID
	if cached, ok := h.cache.Get(key); ok {
		writeJSON(w, http.StatusOK, cached)
		return
	}
	dirs, err := h.upstream.RouteDirections(r.Context(), routeID)
	if err != nil {
		h.logger.Error("mbta route directions failed", "route", routeID, "err", err)
		writeError(w, http.StatusBadGateway, "upstream unavailable")
		return
	}
	if dirs == nil {
		dirs = []string{}
	}
	h.cache.Set(key, dirs, staticCacheTTL)
	writeJSON(w, http.StatusOK, dirs)
}

func writeJSON(w http.ResponseWriter, status int, body any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(body)
}

func writeError(w http.ResponseWriter, status int, message string) {
	writeJSON(w, status, map[string]string{"error": message})
}
