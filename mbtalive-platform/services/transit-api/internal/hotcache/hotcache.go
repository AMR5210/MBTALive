// Package hotcache serves live predictions from the platform's OWN ingestion
// stream instead of proxying MBTA per request. It consumes the same
// `mbta-raw-predictions` Kafka topic that sink-writer/delay-detector consume,
// maintains an in-memory index keyed by stop, and answers /v1/predictions from
// it - so a burst of app traffic costs zero extra MBTA calls.
//
// Opt-in (config.HotCacheEnabled). The handler always falls back to the direct
// MBTA proxy when the store has no data for a stop (cold start, or a stop the
// ingestion stream hasn't produced yet), so enabling it can never return less
// than the proxy would - it's strictly an optimization with a safety net.
//
// The consumer decodes ingestion's Envelope and reuses mbta.StreamMapper (the
// same reshaping the SSE relay uses), so predictions arrive as the app's owned
// Arrival shape with destination resolved from the streamed trip headsigns.
package hotcache

import (
	"context"
	"encoding/json"
	"log/slog"
	"sort"
	"sync"
	"time"

	kafka "github.com/segmentio/kafka-go"

	"mbtalive-platform/transit-api/internal/mbta"
)

// envelope mirrors ingestion's mbta.Envelope (only the fields we need).
type envelope struct {
	EventType string          `json:"event_type"`
	Resource  json.RawMessage `json:"resource"`
	Removed   *struct {
		ID string `json:"id"`
	} `json:"removed"`
}

type stored struct {
	arrival mbta.Arrival
	when    time.Time // parsed arrival (or departure) time, for expiry + ordering
}

// Store is the in-memory hot index. Predictions are indexed under both their
// own (child platform) stop and its parent station, so parent-station queries
// - which is what the app sends - hit directly.
type Store struct {
	mu       sync.RWMutex
	byID     map[string]stored              // prediction id -> entry
	byStop   map[string]map[string]struct{} // stop id (child AND parent) -> prediction ids
	parentOf map[string]string              // child stop -> parent station
}

func NewStore(parentOf map[string]string) *Store {
	if parentOf == nil {
		parentOf = map[string]string{}
	}
	return &Store{
		byID:     make(map[string]stored),
		byStop:   make(map[string]map[string]struct{}),
		parentOf: parentOf,
	}
}

func parseTime(a mbta.Arrival) (time.Time, bool) {
	raw := a.ArrivalTime
	if raw == "" {
		raw = a.DepartureTime
	}
	if raw == "" {
		return time.Time{}, false
	}
	t, err := time.Parse(time.RFC3339, raw)
	return t, err == nil
}

func (s *Store) stopKeys(a mbta.Arrival) []string {
	keys := []string{a.StopID}
	if parent, ok := s.parentOf[a.StopID]; ok && parent != "" && parent != a.StopID {
		keys = append(keys, parent)
	}
	return keys
}

func (s *Store) upsert(a mbta.Arrival) {
	when, ok := parseTime(a)
	if !ok {
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	s.removeLocked(a.ID) // clear any stale stop indexing if the stop changed
	s.byID[a.ID] = stored{arrival: a, when: when}
	for _, key := range s.stopKeys(a) {
		set := s.byStop[key]
		if set == nil {
			set = make(map[string]struct{})
			s.byStop[key] = set
		}
		set[a.ID] = struct{}{}
	}
}

func (s *Store) remove(id string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.removeLocked(id)
}

func (s *Store) removeLocked(id string) {
	old, ok := s.byID[id]
	if !ok {
		return
	}
	for _, key := range s.stopKeys(old.arrival) {
		if set := s.byStop[key]; set != nil {
			delete(set, id)
			if len(set) == 0 {
				delete(s.byStop, key)
			}
		}
	}
	delete(s.byID, id)
}

// Predictions returns the cached future arrivals for a stop (optionally
// filtered by route), and whether the store had any data for that stop. A
// false hit tells the caller to fall back to the MBTA proxy.
func (s *Store) Predictions(stopID, routeID string) ([]mbta.Arrival, bool) {
	s.mu.RLock()
	ids, ok := s.byStop[stopID]
	if !ok || len(ids) == 0 {
		s.mu.RUnlock()
		return nil, false
	}
	now := time.Now()
	hasFuture := false
	out := make([]stored, 0, len(ids))
	for id := range ids {
		e := s.byID[id]
		if e.when.Before(now.Add(-time.Minute)) {
			continue // stale
		}
		hasFuture = true
		if routeID != "" && e.arrival.RouteID != routeID {
			continue
		}
		out = append(out, e)
	}
	s.mu.RUnlock()

	// Only count as a hit if the stop has live (future) data. If everything
	// cached for it is stale, report a miss so the handler proxies fresh data
	// rather than serving an empty list.
	if !hasFuture {
		return nil, false
	}
	sort.Slice(out, func(i, j int) bool { return out[i].when.Before(out[j].when) })
	arrivals := make([]mbta.Arrival, len(out))
	for i, e := range out {
		arrivals[i] = e.arrival
	}
	return arrivals, true
}

// reap drops predictions whose time is well in the past so the store doesn't
// grow unbounded (removes rely on the stream, which can miss some).
func (s *Store) reap() {
	cutoff := time.Now().Add(-5 * time.Minute)
	s.mu.Lock()
	stale := make([]string, 0)
	for id, e := range s.byID {
		if e.when.Before(cutoff) {
			stale = append(stale, id)
		}
	}
	s.mu.Unlock()
	for _, id := range stale {
		s.remove(id)
	}
}

// Consumer feeds a Store from the predictions Kafka topic.
type Consumer struct {
	reader *kafka.Reader
	store  *Store
	mapper *mbta.StreamMapper // remembers trip headsigns across messages
	logger *slog.Logger
}

// NewConsumer builds a reader. groupID should be unique per process so each
// replica gets the full stream and rebuilds its own state (same reasoning as
// apns-pusher's token hydrator). StartOffset=Last: begin at the tip and fill as events arrive;
// stops not yet seen fall back to the proxy.
func NewConsumer(brokers []string, topic, groupID string, store *Store, logger *slog.Logger) *Consumer {
	return &Consumer{
		reader: kafka.NewReader(kafka.ReaderConfig{
			Brokers:     brokers,
			Topic:       topic,
			GroupID:     groupID,
			StartOffset: kafka.LastOffset,
		}),
		store:  store,
		mapper: mbta.NewStreamMapper(),
		logger: logger,
	}
}

// Run consumes until ctx is cancelled.
func (c *Consumer) Run(ctx context.Context) {
	go c.reaper(ctx)
	for {
		msg, err := c.reader.ReadMessage(ctx)
		if err != nil {
			if ctx.Err() != nil {
				_ = c.reader.Close()
				return
			}
			c.logger.Warn("hotcache read error", "err", err)
			continue
		}
		c.apply(msg.Value)
	}
}

func (c *Consumer) apply(value []byte) {
	var env envelope
	if err := json.Unmarshal(value, &env); err != nil {
		return
	}
	if env.Removed != nil && env.Removed.ID != "" {
		c.store.remove(env.Removed.ID)
		return
	}
	if len(env.Resource) == 0 {
		return
	}
	if a, ok, err := c.mapper.Resource(env.Resource); err == nil && ok {
		c.store.upsert(a)
	}
}

func (c *Consumer) reaper(ctx context.Context) {
	ticker := time.NewTicker(time.Minute)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			c.store.reap()
		}
	}
}
