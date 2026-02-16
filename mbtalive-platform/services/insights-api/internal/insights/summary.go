package insights

import (
	"context"
	"fmt"
	"net/http"
	"strings"
	"time"
)

// Summarizer turns a grounded prompt into one plain-English sentence. Satisfied
// by internal/bedrock.Client. Kept as an interface so the handler is testable
// with a fake and doesn't depend on the AWS SDK.
type Summarizer interface {
	Generate(ctx context.Context, prompt string) (string, error)
}

// SetSummarizer wires the (optional) Bedrock summarizer after construction,
// keeping NewHandler's signature free of it.
func (h *Handler) SetSummarizer(s Summarizer) {
	h.summarizer = s
}

const summaryTTL = 30 * time.Minute

type cachedSummary struct {
	text string
	at   time.Time
}

type RouteSummary struct {
	RouteID string `json:"route_id"`
	Summary string `json:"summary"`
}

func (h *Handler) insightsSummary(w http.ResponseWriter, r *http.Request) {
	routeID := r.URL.Query().Get("route_id")
	if routeID == "" {
		writeError(w, http.StatusBadRequest, "route_id is required")
		return
	}

	// Bedrock-only: with no summarizer configured there's simply no summary.
	if h.summarizer == nil {
		writeError(w, http.StatusServiceUnavailable, "summary unavailable")
		return
	}

	if cached, ok := h.cachedSummary(routeID); ok {
		writeJSON(w, http.StatusOK, RouteSummary{RouteID: routeID, Summary: cached})
		return
	}

	prompt, err := h.buildSummaryPrompt(r.Context(), routeID)
	if err != nil {
		h.logger.Error("summary prompt build failed", "route", routeID, "err", err)
		writeError(w, http.StatusInternalServerError, "failed to build summary")
		return
	}

	summary, err := h.summarizer.Generate(r.Context(), prompt)
	if err != nil {
		// Includes the "no AWS credentials configured" case - a 503 the app
		// treats as "omit the summary", never surfaced to the user.
		h.logger.Error("bedrock summary failed", "route", routeID, "err", err)
		writeError(w, http.StatusServiceUnavailable, "summary unavailable")
		return
	}

	summary = strings.TrimSpace(summary)
	h.storeSummary(routeID, summary)
	writeJSON(w, http.StatusOK, RouteSummary{RouteID: routeID, Summary: summary})
}

// buildSummaryPrompt grounds the prompt in this route's real figures so the
// model phrases facts rather than inventing them.
func (h *Handler) buildSummaryPrompt(ctx context.Context, routeID string) (string, error) {
	perf, err := h.store.OnTimePerformance(ctx)
	if err != nil {
		return "", err
	}
	var onTimePct float64
	found := false
	for _, p := range perf {
		if p.RouteID == routeID {
			onTimePct = p.OnTimePct
			found = true
			break
		}
	}
	if !found {
		return "", fmt.Errorf("no performance data for route %s", routeID)
	}

	events, err := h.store.RecentDelayEvents(ctx, routeID, 50)
	if err != nil {
		return "", err
	}

	facts := []string{
		fmt.Sprintf("- Line: %s", routeDisplayName(routeID)),
		fmt.Sprintf("- On-time rate (last 30 days): %d%%", int((onTimePct*100)+0.5)),
	}
	if len(events) > 0 {
		var totalMin, major int
		for _, e := range events {
			totalMin += e.DelaySeconds / 60
			if e.Severity == "major" {
				major++
			}
		}
		facts = append(facts,
			fmt.Sprintf("- Recent delays recorded: %d (avg %d min, %d major)",
				len(events), totalMin/len(events), major),
		)
	} else {
		facts = append(facts, "- Recent delays recorded: none")
	}

	return fmt.Sprintf(`You are a transit rider's assistant. Using ONLY the facts below, write ONE short, friendly, plain-English sentence (max 30 words) summarizing how this line has been performing for the rider's commute. No preamble, no quotes, just the sentence.

Facts:
%s`, strings.Join(facts, "\n")), nil
}

func (h *Handler) cachedSummary(routeID string) (string, bool) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if c, ok := h.summaryCache[routeID]; ok && time.Since(c.at) < summaryTTL {
		return c.text, true
	}
	return "", false
}

func (h *Handler) storeSummary(routeID, text string) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.summaryCache == nil {
		h.summaryCache = map[string]cachedSummary{}
	}
	h.summaryCache[routeID] = cachedSummary{text: text, at: time.Now()}
}

// routeDisplayName gives the model a human line name (mirrors the app's
// MBTAColors.displayName for the Green branches).
func routeDisplayName(routeID string) string {
	switch routeID {
	case "Green-B":
		return "Green Line B"
	case "Green-C":
		return "Green Line C"
	case "Green-D":
		return "Green Line D"
	case "Green-E":
		return "Green Line E"
	default:
		return routeID + " Line"
	}
}
