# ingestion

Holds open SSE connections to MBTA's public streaming endpoints (`/predictions`,
`/vehicles`, `/alerts`) covering every subway route (`filter[route_type]=0,1`)
at once, and republishes each event onto Kafka - keyed by route ID so all
events for a route land on the same partition and are processed in order
downstream.

This is the one service in the platform that talks to MBTA directly; every
other service (`delay-detector`, `sink-writer`, `llm-gateway`) only ever reads
from Kafka.

## Why not one SSE connection per route/stop?

The iOS app's `MBTAStreamingService.swift` intentionally does that - it only
needs the stop currently on screen. This service needs the whole system's data
continuously to compute meaningful delay/on-time-performance analytics, so it
holds exactly 3 connections (one per resource type) instead of one per
route/stop, and lets Kafka fan the volume out to however many consumers need
it.

## Design notes

- **kafka-go over confluent-kafka-go**: pure Go, no cgo/librdkafka in the
  container build. Simpler Dockerfile, smaller image, no libc version
  coupling.
- **Reconnect/backoff**: exponential, 2s -> 60s cap, reset on any successful
  connection - same pattern as the app's `MBTAStreamingService`, applied
  server-side across the whole route set instead of client-side per stop.
- **Alert routing key**: alerts don't carry a `relationships.route` the way
  predictions/vehicles do; the route comes out of `informed_entity` instead
  (falls back to `"unrouted"` for system-wide alerts).
- **Active/standby HA**: a single MBTA SSE stream can't be consumed by more than
  one producer without duplicating events onto Kafka, so this runs 2 replicas
  with Kubernetes leader election - exactly one holds the `ingestion-leader`
  Lease and runs the streams; the other stands by and fails over. Set
  `LEADER_ELECTION=false` (the default out of cluster) to run a single instance
  locally. Horizontal *throughput* scale still happens downstream in the Kafka
  consumer groups, not here - this is availability, not scale-out.

## Observability

Every published event carries a `traceparent` Kafka header (W3C trace
context), injected here and extracted by delay-detector/sink-writer/
llm-gateway - a single trace spans the whole async pipeline, not just one
process. Also emits `mbtalive_ingestion_events_published_total` and
`mbtalive_ingestion_stream_connects_total` (both OTLP -> Prometheus).

## Running locally

```sh
go test ./...
KAFKA_BOOTSTRAP_SERVERS=localhost:9092 go run .
```

## Build

```sh
docker build -t mbtalive-ingestion .
```
