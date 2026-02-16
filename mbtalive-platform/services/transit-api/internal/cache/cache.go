// Package cache is a tiny in-memory TTL cache, not Redis. At this service's
// traffic a per-pod in-memory cache already collapses the
// N-devices-hitting-MBTA problem into one upstream call per TTL window per
// pod; a shared Redis only matters once there are many replicas and the
// duplicate-fetch-per-pod waste shows up.
package cache

import (
	"sync"
	"time"
)

type entry struct {
	value   any
	expires time.Time
}

type Cache struct {
	mu    sync.Mutex
	items map[string]entry
}

func New() *Cache {
	return &Cache{items: make(map[string]entry)}
}

// Get returns the cached value for key if present and unexpired.
func (c *Cache) Get(key string) (any, bool) {
	c.mu.Lock()
	defer c.mu.Unlock()

	e, ok := c.items[key]
	if !ok {
		return nil, false
	}
	if time.Now().After(e.expires) {
		// Keep the entry so GetStale can serve it if the upstream then fails.
		return nil, false
	}
	return e.value, true
}

// GetStale returns the last value stored for key regardless of TTL, so a
// handler can serve stale-but-recent data when the upstream call fails or times
// out rather than erroring - bounding the tail and improving availability.
func (c *Cache) GetStale(key string) (any, bool) {
	c.mu.Lock()
	defer c.mu.Unlock()
	e, ok := c.items[key]
	if !ok {
		return nil, false
	}
	return e.value, true
}

// Set stores value under key for the given TTL.
func (c *Cache) Set(key string, value any, ttl time.Duration) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.items[key] = entry{value: value, expires: time.Now().Add(ttl)}
}
