// Package schedule maintains a *shared* cache of scheduled arrival times,
// refreshed periodically via MBTA's REST /schedules endpoint. Schedules are a
// published timetable, not a live feed - MBTA doesn't offer (and delay
// detection doesn't need) a streaming schedules endpoint the way predictions
// and vehicles have one. This mirrors how MBTALive/MBTAService.swift already
// treats schedules as a periodically-refreshed supplement to live predictions.
//
// Backed by Redis, not an in-memory map. That distinction matters once KEDA
// can scale this service to multiple replicas: an in-memory cache means
// every replica independently refreshes itself from MBTA on its own timer -
// 3 replicas is 3x the schedule-refresh calls for the exact same data. A
// shared Redis cache plus a distributed lock (see acquireRefreshLock) means
// exactly one replica performs the actual MBTA fetch per cycle; every
// replica reads the same shared result.
package schedule

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"fmt"
	"log/slog"
	"net/http"
	"time"

	"github.com/redis/go-redis/v9"
	"go.opentelemetry.io/otel"
	otelmetric "go.opentelemetry.io/otel/metric"
	"go.opentelemetry.io/otel/metric/noop"
)

const (
	currentKey  = "mbta:schedule:current"
	lockKey     = "mbta:schedule:refresh-lock"
	lockTTL     = 5 * time.Minute // generous vs. expected refresh duration - a crashed lock-holder isn't stuck forever
	cacheTTL    = 48 * time.Hour  // safety-net expiry only; a successful refresh renews this well before it matters
	stagingBase = "mbta:schedule:staging"
)

// Store is the read side the detector depends on - kept as an interface so
// the delay-math tests don't need a live Redis or MBTA connection.
type Store interface {
	ScheduledTime(ctx context.Context, tripID, stopID string) (time.Time, bool)
}

type Cache struct {
	redis *redis.Client

	baseURL      string
	apiKey       string
	routeIDs     []string
	httpClient   *http.Client
	logger       *slog.Logger
	requestCount otelmetric.Int64Counter
}

func New(redisClient *redis.Client, baseURL, apiKey string, routeIDs []string, logger *slog.Logger) *Cache {
	// This is the metric the "MBTA API request rate vs. rate limit ceiling"
	// Grafana panel (platform/observability/dashboards/end-to-end-latency.json)
	// reads - the REST-polling counterpart to the app's own rate-limit
	// console logging in MBTALive/MBTAService.swift, made visible as a graph
	// instead of emoji-coded log lines.
	requestCount, err := otel.Meter("mbtalive/delay-detector").Int64Counter(
		"mbta_api_requests_total",
		otelmetric.WithDescription("REST requests made to the MBTA API, by endpoint and outcome"),
	)
	if err != nil {
		// Metric creation only fails on invalid instrument config, never at
		// runtime - a nil-safe no-op counter would add complexity for a case
		// that can't happen with the fixed name/description above.
		requestCount = noop.Int64Counter{}
	}

	return &Cache{
		redis:        redisClient,
		baseURL:      baseURL,
		apiKey:       apiKey,
		routeIDs:     routeIDs,
		httpClient:   &http.Client{Timeout: 30 * time.Second},
		logger:       logger,
		requestCount: requestCount,
	}
}

func (c *Cache) ScheduledTime(ctx context.Context, tripID, stopID string) (time.Time, bool) {
	val, err := c.redis.HGet(ctx, currentKey, key(tripID, stopID)).Result()
	if err != nil {
		if err != redis.Nil {
			c.logger.Error("redis HGET failed", "err", err)
		}
		return time.Time{}, false
	}
	t, err := time.Parse(time.RFC3339, val)
	if err != nil {
		return time.Time{}, false
	}
	return t, true
}

// Refresh re-fetches today's published schedule for every tracked route and
// atomically swaps the shared cache - but only if this replica wins the
// distributed lock. Every replica calls Refresh on the same ticker interval;
// exactly one of them does real work per cycle.
func (c *Cache) Refresh(ctx context.Context) error {
	token, err := randomToken()
	if err != nil {
		return fmt.Errorf("generate lock token: %w", err)
	}

	acquired, err := c.acquireRefreshLock(ctx, token)
	if err != nil {
		return fmt.Errorf("acquire refresh lock: %w", err)
	}
	if !acquired {
		c.logger.Info("schedule refresh skipped - another replica holds the lock")
		return nil
	}
	defer func() {
		if err := c.releaseRefreshLock(ctx, token); err != nil {
			c.logger.Error("failed to release schedule refresh lock", "err", err)
		}
	}()

	next := make(map[string]string, 4096) // tripID|stopID -> RFC3339 string
	today := time.Now().Format("2006-01-02")

	for _, routeID := range c.routeIDs {
		entries, err := c.fetchRouteSchedule(ctx, routeID, today)
		if err != nil {
			c.logger.Error("schedule fetch failed", "route", routeID, "err", err)
			continue // one bad route shouldn't blank out the whole cache
		}
		for k, v := range entries {
			next[k] = v.Format(time.RFC3339)
		}
	}

	if len(next) == 0 {
		// Every route fetch failed (or MBTA returned nothing) - leave
		// whatever's already in Redis in place rather than replacing a
		// working cache with an empty one.
		c.logger.Warn("schedule refresh produced no entries - leaving existing cache in place")
		return nil
	}

	staging := fmt.Sprintf("%s:%d", stagingBase, time.Now().UnixNano())
	if err := c.writeHash(ctx, staging, next); err != nil {
		return fmt.Errorf("write staging hash: %w", err)
	}
	// RENAME is atomic in Redis - every replica's ScheduledTime reads either
	// the fully-old or fully-new hash, never a partially-written one.
	if err := c.redis.Rename(ctx, staging, currentKey).Err(); err != nil {
		return fmt.Errorf("rename staging to current: %w", err)
	}
	if err := c.redis.Expire(ctx, currentKey, cacheTTL).Err(); err != nil {
		c.logger.Error("failed to set schedule cache TTL", "err", err) // non-fatal; cache still works, just without the safety-net expiry
	}

	c.logger.Info("schedule cache refreshed", "entries", len(next))
	return nil
}

func (c *Cache) writeHash(ctx context.Context, key string, fields map[string]string) error {
	args := make([]any, 0, len(fields)*2)
	for k, v := range fields {
		args = append(args, k, v)
	}
	return c.redis.HSet(ctx, key, args...).Err()
}

// acquireRefreshLock is a standard single-instance Redis lock (SET NX EX),
// not a multi-node Redlock: this platform runs one Redis instance and doesn't
// need cross-instance consensus for a cache-refresh coordination problem this
// small.
func (c *Cache) acquireRefreshLock(ctx context.Context, token string) (bool, error) {
	ok, err := c.redis.SetNX(ctx, lockKey, token, lockTTL).Result()
	if err != nil {
		return false, err
	}
	return ok, nil
}

// releaseRefreshLock only deletes the lock if it still holds our token - a
// compare-and-delete via Lua script, run atomically server-side. Without
// this, a replica whose lock expired mid-refresh (e.g. a slow MBTA response)
// could delete a *different* replica's lock after that replica had already
// acquired it - a classic distributed-lock correctness bug.
var releaseLockScript = redis.NewScript(`
if redis.call("GET", KEYS[1]) == ARGV[1] then
	return redis.call("DEL", KEYS[1])
else
	return 0
end
`)

func (c *Cache) releaseRefreshLock(ctx context.Context, token string) error {
	return releaseLockScript.Run(ctx, c.redis, []string{lockKey}, token).Err()
}

func randomToken() (string, error) {
	b := make([]byte, 16)
	if _, err := rand.Read(b); err != nil {
		return "", err
	}
	return hex.EncodeToString(b), nil
}
