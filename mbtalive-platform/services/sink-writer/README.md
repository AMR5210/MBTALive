# sink-writer

The platform's persistence layer. Consumes all four Kafka topics and never
talks to MBTA or the app directly:

- `mbta-raw-predictions`, `mbta-raw-vehicles`, `mbta-raw-alerts` -> archived
  verbatim as gzipped NDJSON to the MinIO data lake, partitioned by ingestion
  date (`raw/{topic}/year=/month=/day=/*.ndjson.gz`). Predictions are also
  deduped into `observed_arrivals` in Postgres.
- `mbta-delay-events` -> archived the same way, and inserted into the
  `delay_events` TimescaleDB hypertable.

## Why `observed_arrivals` exists

The app's "Insights" tab needs an on-time-performance percentage, which needs
both a numerator (delayed arrivals) and a denominator (all arrivals) -
`mbta-delay-events` alone only ever tells you about the delayed side.
`observed_arrivals` records every prediction with a real `arrival_time`,
deduped via `ON CONFLICT (day, trip_id, stop_id) DO NOTHING` rather than an
in-memory set - that's what makes it safe to run more than one replica of this
service without double-counting when Kafka rebalances mid-stream. The
`on_time_performance_30d` view (see `internal/store/migrations/0001_init.up.sql`)
computes the percentage as a LEFT JOIN against `delay_events` rather than
sink-writer maintaining its own running counters.

## Why archive raw data at all, given delay-detector already extracts the
## signal that matters

This is the lambda-architecture piece: `delay-events` is the real-time path
for immediate notifications, but the raw archive in MinIO is what a future
batch job (or ad-hoc analysis) would need to recompute historical metrics
differently, backfill a bug fix in the delay math, or train a model - none of
which is possible from an already-filtered stream.

## Ownership

This service owns its Postgres schema (`internal/store/migrations/`), applied
on every startup via [golang-migrate](https://github.com/golang-migrate/migrate)
- a `schema_migrations` table (which it manages) tracks the applied version,
so this is forward-only version history with a real rollback path
(`migrate ... down`), not a `CREATE TABLE IF NOT EXISTS` file re-run on
every pod start. No other service writes to these tables.

Rolling back isn't something the service does to itself automatically -
that stays a deliberate operator action, run from wherever the `migrate`
CLI has network access to Postgres and a checkout of this repo. Note the
`pgx5://` scheme, not `postgres://` - that's what selects golang-migrate's
pgx/v5 driver package, the same one `Store.Migrate` uses in-process:

```sh
migrate -source "file://internal/store/migrations" \
  -database "${POSTGRES_DSN/postgres:\/\//pgx5:\/\/}" down 1
```

## Scaling

KEDA autoscales this on Kafka consumer lag
(`terraform/modules/platform/keda.tf`,
`platform/keda/sink-writer-scaledobject.yaml.tpl`) - one trigger per topic,
since all four are consumed under the same `sink-writer` consumer group name
but Kafka tracks lag per topic-partition independently regardless of shared
group naming. KEDA scales on whichever topic's lag is currently highest.

## Observability

This is the trace's last hop for raw topics (extracts and closes out the span
- nothing republishes downstream) and an intermediate hop for delay-events
(extracts, persists, records `mbtalive_e2e_latency_seconds` - the fullest
end-to-end measurement in the platform: original MBTA event through
ingestion and delay-detector to durable storage here). Also emits
`mbtalive_sink_writer_records_archived_total` per topic.

## Running locally

```sh
go test ./...
KAFKA_BOOTSTRAP_SERVERS=localhost:9092 PGHOST=localhost MINIO_ENDPOINT=localhost:9000 go run .
```
