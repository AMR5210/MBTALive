package schedule

import (
	"context"
	"fmt"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"testing"
	"time"

	"github.com/alicebob/miniredis/v2"
	"github.com/redis/go-redis/v9"
)

func newTestCache(t *testing.T, baseURL string) (*Cache, *redis.Client, *miniredis.Miniredis) {
	t.Helper()
	mr := miniredis.RunT(t)
	client := redis.NewClient(&redis.Options{Addr: mr.Addr()})
	t.Cleanup(func() { client.Close() })

	logger := slog.New(slog.NewTextHandler(testWriter{t}, nil))
	cache := New(client, baseURL, "", []string{"Red"}, logger)
	return cache, client, mr
}

// testWriter routes slog output through t.Log so test failures show the
// relevant log lines instead of interleaving with go test's own output.
type testWriter struct{ t *testing.T }

func (w testWriter) Write(p []byte) (int, error) {
	w.t.Log(string(p))
	return len(p), nil
}

// mbtaScheduleServer returns a stub of MBTA's /schedules endpoint. Writes the
// response as a raw JSON literal rather than constructing scheduleResponse
// values directly - that type's Data field is an anonymous struct, and
// duplicating its exact shape here would be fragile busywork for a test
// fixture with no logic of its own to verify.
func mbtaScheduleServer(t *testing.T, tripID, stopID, arrivalTime string) (*httptest.Server, *int32) {
	t.Helper()
	var calls int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&calls, 1)
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprintf(w, `{"data":[{"attributes":{"arrival_time":%q},"relationships":{"trip":{"data":{"id":%q}},"stop":{"data":{"id":%q}}}}]}`,
			arrivalTime, tripID, stopID)
	}))
	t.Cleanup(server.Close)
	return server, &calls
}

func TestScheduledTimeMissingKeyReturnsFalse(t *testing.T) {
	cache, _, _ := newTestCache(t, "")
	_, ok := cache.ScheduledTime(context.Background(), "trip1", "stop1")
	if ok {
		t.Fatal("expected false for a key never written")
	}
}

func TestRefreshPopulatesCacheAndScheduledTimeReadsItBack(t *testing.T) {
	arrival := "2026-07-24T08:00:00Z"
	server, calls := mbtaScheduleServer(t, "trip1", "stop1", arrival)
	cache, _, _ := newTestCache(t, server.URL)

	if err := cache.Refresh(context.Background()); err != nil {
		t.Fatalf("Refresh failed: %v", err)
	}
	if atomic.LoadInt32(calls) != 1 {
		t.Fatalf("expected exactly 1 MBTA call for 1 route, got %d", *calls)
	}

	got, ok := cache.ScheduledTime(context.Background(), "trip1", "stop1")
	if !ok {
		t.Fatal("expected ScheduledTime to find the refreshed entry")
	}
	want, _ := time.Parse(time.RFC3339, arrival)
	if !got.Equal(want) {
		t.Fatalf("expected %v, got %v", want, got)
	}
}

func TestRefreshSkipsWhenAnotherReplicaHoldsTheLock(t *testing.T) {
	server, calls := mbtaScheduleServer(t, "trip1", "stop1", "2026-07-24T08:00:00Z")
	cache, redisClient, _ := newTestCache(t, server.URL)

	// Simulate another replica already holding the refresh lock.
	if err := redisClient.SetNX(context.Background(), lockKey, "other-replica-token", lockTTL).Err(); err != nil {
		t.Fatalf("failed to seed lock: %v", err)
	}

	if err := cache.Refresh(context.Background()); err != nil {
		t.Fatalf("Refresh should not error when the lock is held: %v", err)
	}
	if atomic.LoadInt32(calls) != 0 {
		t.Fatalf("expected zero MBTA calls when another replica holds the lock, got %d", *calls)
	}
}

func TestReleaseLockDoesNotDeleteAnotherReplicasLock(t *testing.T) {
	cache, redisClient, _ := newTestCache(t, "")
	ctx := context.Background()

	if err := redisClient.Set(ctx, lockKey, "other-replicas-token", lockTTL).Err(); err != nil {
		t.Fatalf("failed to seed lock: %v", err)
	}

	// Attempt to release with a DIFFERENT token than what's stored - this is
	// exactly the scenario the compare-and-delete script exists to prevent:
	// our lock TTL expired and someone else acquired it, so our deferred
	// release must not delete their lock out from under them.
	if err := cache.releaseRefreshLock(ctx, "our-token"); err != nil {
		t.Fatalf("releaseRefreshLock returned an error: %v", err)
	}

	val, err := redisClient.Get(ctx, lockKey).Result()
	if err != nil {
		t.Fatalf("expected the other replica's lock to still exist, got error: %v", err)
	}
	if val != "other-replicas-token" {
		t.Fatalf("expected other replica's lock untouched, got %q", val)
	}
}

func TestReleaseLockDeletesOwnLock(t *testing.T) {
	cache, redisClient, _ := newTestCache(t, "")
	ctx := context.Background()

	if err := redisClient.Set(ctx, lockKey, "our-token", lockTTL).Err(); err != nil {
		t.Fatalf("failed to seed lock: %v", err)
	}
	if err := cache.releaseRefreshLock(ctx, "our-token"); err != nil {
		t.Fatalf("releaseRefreshLock returned an error: %v", err)
	}

	exists, err := redisClient.Exists(ctx, lockKey).Result()
	if err != nil {
		t.Fatalf("unexpected error checking lock existence: %v", err)
	}
	if exists != 0 {
		t.Fatal("expected our own lock to be deleted")
	}
}

func TestRefreshLeavesExistingCacheInPlaceWhenAllRoutesFail(t *testing.T) {
	failingServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusInternalServerError)
	}))
	t.Cleanup(failingServer.Close)

	cache, redisClient, _ := newTestCache(t, failingServer.URL)
	ctx := context.Background()

	// Seed an existing, working cache entry directly, as if a previous
	// successful refresh had populated it.
	if err := redisClient.HSet(ctx, currentKey, "trip1|stop1", "2026-07-24T08:00:00Z").Err(); err != nil {
		t.Fatalf("failed to seed existing cache: %v", err)
	}

	if err := cache.Refresh(ctx); err != nil {
		t.Fatalf("Refresh should not error just because MBTA is failing: %v", err)
	}

	_, ok := cache.ScheduledTime(ctx, "trip1", "stop1")
	if !ok {
		t.Fatal("expected the pre-existing cache entry to survive a failed refresh, not be wiped out")
	}
}
