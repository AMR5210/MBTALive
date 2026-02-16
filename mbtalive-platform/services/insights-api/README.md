# insights-api

The read side of the platform's persistence layer - a small, dedicated HTTP
API over the Postgres/TimescaleDB tables `sink-writer` writes. Kept as a
separate service (a CQRS-lite split) rather than a read endpoint bolted onto
`sink-writer`, whose job is otherwise entirely "consume Kafka, write
storage" - adding a public read API to a write-path service would blur that.

## Endpoints

- `GET /v1/on-time-performance` -> `[{ "route_id": "Red", "on_time_pct": 0.92 }, ...]`,
  backed by `sink-writer`'s `on_time_performance_30d` view.
- `GET /v1/delay-events?route_id=Red&limit=20` -> recent delay events for a
  route, most recent first. `route_id` is required; `limit` defaults to 20,
  clamped to 100.

## Why cluster-internal only

No cloud LoadBalancer here, same as everywhere else in this platform (see
`docs/deployment.md`'s "Why no LoadBalancer Service"). For local access:

```sh
kubectl -n mbtalive port-forward svc/insights-api 8080:8080
curl localhost:8080/v1/on-time-performance
```

A real internet-facing deployment (the iOS app calling this from an actual
device, not a simulator on the same machine as the port-forward) would need
an Ingress/TLS - not on by default, to keep this platform's cost/teardown
surface small, but it does exist:
`terraform/modules/platform/ingress.tf` (`ingress_enabled = true`) puts this
behind Envoy Gateway (Gateway API) + cert-manager at
`https://insights.<ingress_hostname>`.
Worth knowing before assuming it works from a phone off your local
network with the default settings.

## Why these endpoints have no auth

Considered and deliberately left open, not overlooked - this came up directly
while building `account-service`. The reasoning:

- What's exposed is aggregate, non-sensitive stats (route-level on-time %,
  recent delay events) - no user data, nothing personal.
- `account-service` now exists and could gate this behind a signed-in user,
  but that would be solving the wrong problem: the actual gap here is "prove
  the request came from the real app," not "prove a human logged in." Login
  was scoped, deliberately, to unlock exactly one thing - commute sync (see
  `account-service/README.md`) - and putting a user-auth check in front of
  Insights would silently make it require sign-in, reversing that.
- The proportionate fix for "prove it's really the app" would be client
  attestation (Apple's App Attest/DeviceCheck) - cryptographic, no
  extractable shared secret - but that's real added complexity for data
  that isn't sensitive enough to justify it here. Noted as the correct next
  step if this ever needs to be internet-facing rather than
  port-forward-only.

## Known simplification: shared Postgres credentials

Connects using the same `mbtalive-db-credentials` Secret `sink-writer`
writes with, not a separate read-only Postgres role. Acceptable here; a hardened deployment should create a dedicated read-only role via
CloudNativePG's `managed.roles` and use that instead. Flagging this rather
than silently assuming least-privilege was already handled.

## Observability

No Kafka header carrier here, unlike the other three Go services - this is a
pure read API, not part of the event pipeline, so there's no upstream trace
context to extract; every request starts a fresh trace. Emits
`insights_api_request_duration_seconds` (by route and status code) via a
thin middleware (`internal/telemetry/middleware.go`) that wraps the handlers
without touching their tested logic in `internal/insights`.

## Running locally

```sh
go test ./...
PGHOST=localhost go run .
```
