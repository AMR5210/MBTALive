# Performance & latency SLOs

The app's read path is `iOS app → transit-api → MBTA v3 API`, so its latency is
dominated by **one dependency we don't control** (MBTA). You can't make MBTA's
server faster; the optimization is therefore about **avoiding the upstream call,
serving from push, and bounding the tail** — then measuring it in percentiles.

## Targets (`transit-api` `/v1/predictions`)

| Percentile | Target | Rationale |
|---|---|---|
| p50 | < 200 ms | Steady state is a cache hit (hot cache / fresh proxy cache) — memory, not network |
| p95 | < 600 ms | Occasional proxy call to MBTA on a cache miss |
| p99 | < 1 s | Tail is capped by `MBTA_TIMEOUT` (4s) + serve-stale-on-error, not MBTA's worst case |

Enforced two ways: the k6 thresholds in `docs/loadtest/predictions.js` (as a
check) and the `TransitAPIReadLatencySLOBreach` alert in
`platform/observability/slo-alerts.yaml` (p99 > 1s for 5m).

## Strategies (what actually moves the percentiles)

1. **Hot cache (Kafka-fed, on by default)** — `/v1/predictions` is served from
   the platform's own `mbta-raw-predictions` stream in memory, so the common
   case never touches MBTA. Sub-millisecond vs. a network round-trip.
2. **In-memory TTL cache** — on a hot-cache miss, N devices collapse into one
   MBTA call per TTL window per pod.
3. **SSE push, not polling** — live updates arrive over one open stream
   (`/v1/predictions/stream`), removing repeated request latency for the live view.
4. **Bounded tail** — every MBTA request has a tight `MBTA_TIMEOUT` (4s), so a
   slow upstream can't stall a `/v1` call; and on a timeout/error the handler
   **serves the last cached value** (`Cache.GetStale`) instead of failing, so a
   bad MBTA moment shows as slightly-stale data, not a 502 spike.

## How to measure

- **Grafana**: the "transit-api read latency (p50/p95/p99)" panel in
  `platform/observability/dashboards/end-to-end-latency.json`, off the
  `transit_api_request_duration_seconds` histogram.
- **Load test**: `k6 run docs/loadtest/predictions.js` (see its header) — prints
  p50/p90/p95/p99 and fails if the SLO is missed.

## Not premature

This deliberately isn't code micro-tuning: the latency is upstream-bound, so the
wins are caching + push + a timeout guardrail, and the value is stating the SLOs
and measuring them — not optimizing a hot loop that isn't the bottleneck.
