# delay-detector

Consumes `mbta-raw-predictions`, joins each prediction against its scheduled
arrival time, and publishes to `mbta-delay-events` when the delta crosses a
threshold. It turns MBTA's raw predicted-vs-scheduled gap into an explicit,
severity-tagged delay event (minor or major); the historical and pattern
layers live in `sink-writer` and `llm-gateway`.

## Why a schedule cache instead of streaming schedules

MBTA schedules are a published, static-for-the-day timetable - there's no
`/schedules` SSE endpoint, and there doesn't need to be. `internal/schedule`
refreshes a `trip_id|stop_id -> scheduled_time` map hourly via a plain REST
call per tracked route, matching how `MBTALive/MBTAService.swift` already
treats schedules as a periodic supplement to live predictions rather than
something to stream.

## Why this cache is in Redis, not an in-memory map

It used to be an in-memory `map[string]time.Time`, which was fine for one
replica - but once KEDA (see "Scaling" below) can scale this service to
multiple replicas, an in-memory cache means every replica independently
refreshes itself from MBTA on its own hourly timer. 3 replicas silently
becomes 3x the schedule-refresh calls for identical data - the kind of thing
that's easy to miss when you add autoscaling without re-examining what each
replica owns privately.

`internal/schedule` is now backed by a shared Redis instance
(`terraform/modules/platform/redis.tf`), with a distributed lock (`SET NX
EX`, released via a compare-and-delete Lua script so a replica never deletes
a *different* replica's lock) ensuring only one replica performs the actual
MBTA fetch per refresh cycle - every replica reads the same shared result.
The full swap-in-new-data step uses Redis's atomic `RENAME` so no reader
ever sees a partially-written cache. All of this is exercised in
`internal/schedule/cache_test.go` against a real (in-memory, via
`miniredis`) Redis server - lock contention, compare-and-delete correctness,
and the atomic swap are the parts the tests focus on.

## What the tests cover

`internal/detector.Evaluate` is a pure function (prediction + schedule lookup
+ thresholds + clock -> optional delay event) with no Kafka or HTTP
dependency, so `internal/detector/detector_test.go` covers the actual business
logic - on-time, minor delay, major delay, early trains, and missing schedule
data - without needing a live cluster. This is deliberately the most
thoroughly tested code in the whole platform, since it's the only place a bug
would silently produce wrong analytics or a wrong AI-generated notification
downstream.

## Scaling

Safe to run multiple replicas: Kafka rebalances `mbta-raw-predictions`'
partitions (one per route) across whichever replicas are alive. KEDA
autoscales this on consumer lag (`terraform/modules/platform/keda.tf`,
`platform/keda/delay-detector-scaledobject.yaml.tpl`) rather than CPU - a
consumer blocked waiting on the schedule cache or Kafka I/O looks idle on a
CPU graph even while falling behind, so lag is the signal that actually
reflects whether this service is keeping up.

## Observability

Extracts the trace context ingestion started (from the consumed message's
`traceparent` header) and re-injects it onto the delay-event it publishes -
one continuous trace across the Kafka hop. Also emits `mbta_api_requests_total`
(the schedule-cache's REST calls - the server-side counterpart to the app's
own rate-limit-conscious logging in `MBTAService.swift`) and
`mbtalive_e2e_latency_seconds` (original MBTA event -> this delay-event being
published) - both back the dashboards built in `platform/observability`.

## Running locally

```sh
go test ./...
KAFKA_BOOTSTRAP_SERVERS=localhost:9092 go run .
```
