# apns-pusher

The platform's single hop to Apple Push Notification service (APNs). It merges
two former services that were both just "hold an APNs connection and send a
push", split only by payload type:

- **push-bridge** → per-user notification **alerts**
- **live-activity-pusher** → Live Activity **ContentState** updates

Same cert, same connection concern, same failure mode, so one deployable. See
"Service boundaries" in the platform README for why this was the one merge a
lean build makes.

## How it works

Both halves run in one process, sharing one config and one APNs cert path.

**Notification delivery (was push-bridge)**: two goroutines over an in-memory
token map:
- *token hydrator*: consumes the log-compacted `mbta-device-tokens` topic into
  a `user_id -> {device tokens}` map. A unique consumer group per process
  replays the whole compacted log on every restart.
- *notification consumer*: consumes `mbta-notifications`; for each per-user
  notification, looks up that user's tokens and sends an APNs alert (title from
  the notification `kind`, body = the LLM-written text). System-wide
  notifications (no `user_id`) are skipped.

**Live Activity updates (was live-activity-pusher)**: a Kafka consumer + a
push-token registry + an HTTP registration API:
- clients register their ActivityKit push token (and route/stop context) over
  HTTP (`internal/liveactivity/httpapi`);
- a consumer folds `mbta-raw-predictions` into a per-activity registry;
- a pusher sends fresh `ContentState` to APNs on changes and on a heartbeat
  (so the lock-screen "minutes until" counts down between MBTA events), deduping
  on an arrivals signature to save the APNs budget.

## Built but NOT wired (dry-run)

With no APNs auth key configured (`APNS_KEY_PATH` unset), **both** delivery
paths run in **dry-run mode**: they build the exact APNs request and **log** it
instead of sending, so the service is fully runnable/testable without the paid
Apple Developer key. To go live, mount the `.p8` key: the `mbtalive-apns-key`
secret at `/etc/apns` (Vault/ESO wiring in
`terraform/modules/platform/apns-pusher.tf`); no code changes.

Also still not wired: the `account-service` endpoint that would *populate*
`mbta-device-tokens`. For now a token can be injected onto the topic by hand to
exercise the alert path.

## Layout

- `internal/{apns,kafkaio,tokenstore,wire}`: the notification-delivery half.
- `internal/liveactivity/{apns,kafkaio,registry,httpapi,wire}`: the Live
  Activity half (namespaced to avoid package collisions; two APNs clients, one
  per payload type, cheap, and avoids reconciling two push implementations).
- `internal/{config,telemetry}`: shared.

## Config

Env (see `internal/config`): `KAFKA_BOOTSTRAP_SERVERS`,
`KAFKA_TOPIC_NOTIFICATIONS`, `KAFKA_TOPIC_DEVICE_TOKENS`,
`NOTIFICATIONS_CONSUMER_GROUP`, `KAFKA_TOPIC_PREDICTIONS`,
`PREDICTIONS_CONSUMER_GROUP`, `PUSH_INTERVAL_SECONDS`, `HTTP_ADDR`,
`OTEL_EXPORTER_OTLP_ENDPOINT`, and the APNs set (`APNS_KEY_PATH`, `APNS_KEY_ID`,
`APNS_TEAM_ID`, `APNS_BUNDLE_ID`, `APNS_HOST`).

## Tests

```
go test ./...
```

Cover the wire parsers, the token store, the Live Activity registry, and both
APNs payload shapes + dry-run paths, no Kafka or Apple key needed.
