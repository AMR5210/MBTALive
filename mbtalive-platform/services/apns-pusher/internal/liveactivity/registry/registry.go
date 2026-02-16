// Package registry is the pusher's in-memory state: which Live Activities are
// registered (activity id -> push token + context) and the current set of
// MBTA predictions per stop. It turns a stream of prediction envelopes plus a
// clock into the per-activity ContentState the client renders.
//
// In-memory: a registration is only meaningful while its activity
// is alive (hours at most, capped client-side), and a pod restart just means
// clients re-register on their next token update. Nothing here is worth a
// database - it mirrors the platform's "no state a restart can't rebuild"
// stance for the streaming path.
package registry

import (
	"encoding/json"
	"math"
	"sort"
	"sync"
	"time"

	"mbtalive-platform/apns-pusher/internal/liveactivity/wire"
)

// maxArrivals matches the client UI, which shows at most three upcoming trains.
const maxArrivals = 3

// LiveArrival mirrors MBTALiveActivityAttributes.ContentState.LiveArrival on
// the client. Dates are Unix epoch seconds - see the client's explicit
// epoch-seconds Codable in SharedDataManager.swift; both sides agree on this
// so the APNs content-state decodes deterministically.
type LiveArrival struct {
	Destination  string `json:"destination"`
	MinutesUntil int    `json:"minutesUntil"`
	ArrivalTime  int64  `json:"arrivalTime"`
	IsRealTime   bool   `json:"isRealTime"`
}

// ContentState mirrors MBTALiveActivityAttributes.ContentState.
type ContentState struct {
	Arrivals  []LiveArrival `json:"arrivals"`
	UpdatedAt int64         `json:"updatedAt"`
}

// Registration is the context a client sends when it hands us its push token.
type Registration struct {
	ActivityID        string `json:"activity_id"`
	PushToken         string `json:"push_token"`
	RouteID           string `json:"route_id"`
	RouteName         string `json:"route_name"`
	StopID            string `json:"stop_id"`
	StopName          string `json:"stop_name"`
	DestinationLabel  string `json:"destination_label"`
	DirectionID       int    `json:"direction_id"`
	StaleAfterSeconds int    `json:"stale_after_seconds"`
}

// Push is one activity's desired update: token + rendered state.
type Push struct {
	ActivityID string
	Token      string
	StaleAfter time.Duration
	State      ContentState
}

type predEntry struct {
	stopID      string
	routeID     string
	directionID int
	arrival     time.Time
}

type Registry struct {
	mu    sync.Mutex
	regs  map[string]Registration
	preds map[string]predEntry
}

func New() *Registry {
	return &Registry{
		regs:  make(map[string]Registration),
		preds: make(map[string]predEntry),
	}
}

func (r *Registry) Register(reg Registration) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.regs[reg.ActivityID] = reg
}

// Deregister drops an activity and reports whether it was present.
func (r *Registry) Deregister(activityID string) bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	_, ok := r.regs[activityID]
	delete(r.regs, activityID)
	return ok
}

func (r *Registry) RegistrationCount() int {
	r.mu.Lock()
	defer r.mu.Unlock()
	return len(r.regs)
}

// Apply folds one prediction envelope into the cache. reset/add/update upsert
// the prediction; remove deletes it by id. Envelopes without an arrival_time
// (e.g. a trip's origin stop, which only has a departure) are ignored - they
// can't place a train on a countdown.
func (r *Registry) Apply(env wire.Envelope) {
	r.mu.Lock()
	defer r.mu.Unlock()

	switch env.EventType {
	case wire.EventRemove:
		if env.Removed != nil {
			delete(r.preds, env.Removed.ID)
		}
	case wire.EventReset, wire.EventAdd, wire.EventUpdate:
		if env.Resource == nil {
			return
		}
		var attrs wire.PredictionAttributes
		if err := json.Unmarshal(env.Resource.Attributes, &attrs); err != nil {
			return
		}
		if attrs.ArrivalTime == nil || *attrs.ArrivalTime == "" {
			// No arrival time: not a boardable arrival at this stop. If we had
			// a stale entry for this id, drop it rather than keep it around.
			delete(r.preds, env.Resource.ID)
			return
		}
		arrival, err := time.Parse(time.RFC3339, *attrs.ArrivalTime)
		if err != nil {
			return
		}
		stopID := env.Resource.StopID()
		if stopID == "" {
			return
		}
		r.preds[env.Resource.ID] = predEntry{
			stopID:      stopID,
			routeID:     env.RouteID,
			directionID: attrs.DirectionID,
			arrival:     arrival,
		}
	}
}

// Snapshot renders the current desired state for every registered activity as
// of now. Predictions already in the past are dropped. The result is stable
// (sorted) so callers can dedupe identical consecutive states.
func (r *Registry) Snapshot(now time.Time) []Push {
	r.mu.Lock()
	defer r.mu.Unlock()

	pushes := make([]Push, 0, len(r.regs))
	for _, reg := range r.regs {
		state := r.stateForLocked(reg, now)
		staleAfter := time.Duration(reg.StaleAfterSeconds) * time.Second
		if staleAfter <= 0 {
			staleAfter = 5 * time.Minute
		}
		pushes = append(pushes, Push{
			ActivityID: reg.ActivityID,
			Token:      reg.PushToken,
			StaleAfter: staleAfter,
			State:      state,
		})
	}
	sort.Slice(pushes, func(i, j int) bool { return pushes[i].ActivityID < pushes[j].ActivityID })
	return pushes
}

// stateForLocked builds one activity's ContentState. Caller holds r.mu.
func (r *Registry) stateForLocked(reg Registration, now time.Time) ContentState {
	var candidates []time.Time
	for _, p := range r.preds {
		if p.stopID != reg.StopID {
			continue
		}
		if reg.DirectionID >= 0 && p.directionID != reg.DirectionID {
			continue
		}
		if p.arrival.Before(now) {
			continue
		}
		candidates = append(candidates, p.arrival)
	}
	sort.Slice(candidates, func(i, j int) bool { return candidates[i].Before(candidates[j]) })

	label := reg.DestinationLabel
	if label == "" {
		label = reg.RouteName
	}

	arrivals := make([]LiveArrival, 0, maxArrivals)
	for _, arrival := range candidates {
		if len(arrivals) >= maxArrivals {
			break
		}
		minutes := int(math.Round(arrival.Sub(now).Minutes()))
		if minutes < 0 {
			minutes = 0
		}
		arrivals = append(arrivals, LiveArrival{
			Destination:  label,
			MinutesUntil: minutes,
			ArrivalTime:  arrival.Unix(),
			IsRealTime:   true, // sourced from live predictions, never schedule
		})
	}

	return ContentState{Arrivals: arrivals, UpdatedAt: now.Unix()}
}

// PruneExpired drops predictions that arrived more than grace ago, so the
// cache doesn't grow without bound on a long-running pod. Returns how many
// were removed (handy for a metric/log).
func (r *Registry) PruneExpired(now time.Time, grace time.Duration) int {
	r.mu.Lock()
	defer r.mu.Unlock()
	removed := 0
	for id, p := range r.preds {
		if p.arrival.Before(now.Add(-grace)) {
			delete(r.preds, id)
			removed++
		}
	}
	return removed
}
