# transit-api

The platform's **edge to MBTA's v3 API**: a Backend-for-Frontend (BFF). The
mobile app calls *this* service instead of hitting `api-v3.mbta.com` directly.

This is **step 1 of the BFF migration**: move the third-party integration and
its API key off the client and behind the platform.

## Why this exists

Previously the iOS app called MBTA directly with the API key compiled into the
binary. That means: the key ships in every install, every device is its own
consumer of MBTA's rate limit (no shared cache), and the app is coupled to
MBTA's response schema (an MBTA change needs an App Store release). transit-api
fixes all three:

- **Key stays server-side**: from the `mbta-api-credentials` Secret, never in the app.
- **Shared cache + one rate-limit budget**: N devices collapse into one upstream call per TTL window (`PREDICTIONS_TTL`, `ALERTS_TTL`).
- **A contract you own**: the app depends on the `/v1` shapes in `openapi.yaml`, not MBTA's JSON:API. Upstream changes are absorbed here.

## Endpoints (`/v1` contract, see `openapi.yaml`)

- `GET /v1/predictions?stop_id=70239&route_id=Green-E` → `[{ "route_id", "trip_id", "stop_id", "direction_id", "destination", "arrival_time", "departure_time", "status", "real_time" }, ...]`
- `GET /v1/alerts?stop_id=70239&route_id=Green-E` → `[{ "id", "header", "description", "effect", "severity" }, ...]`
- `GET /healthz`

`stop_id` is required. An MBTA failure surfaces as **502** (gateway error), not 500.

## Running locally

```sh
go test ./...
MBTA_API_KEY=<your key> go run .
curl "localhost:8080/v1/predictions?stop_id=70239&route_id=Green-E"
```

Without `MBTA_API_KEY` it still runs on MBTA's anonymous (rate-limited) tier and logs a warning.

## Deploying

`ClusterIP` only, like the rest of the platform (`kubectl -n mbtalive
port-forward svc/transit-api 8080:8080`). A real internet-facing
deployment goes behind the Envoy Gateway + cert-manager ingress
(`terraform/modules/platform/ingress.tf`).

**Infra prerequisites in-cluster:**

1. **Secret** `mbta-api-credentials` with key `api-key` in the `mbtalive`
   namespace (delivered via Vault/ESO, same as the DB app credentials).
2. **Egress NetworkPolicy**: the platform is deny-by-default; the
   `transit-api` policy (egress to `api-v3.mbta.com:443` + DNS + OTLP) is in
   `terraform/modules/platform/network-policies.tf`, and the ArgoCD app is in
   `argocd/apps/transit-api.yaml`.

## Status

- ✅ Full `/v1` read surface (routes, stops, predictions, schedules, alerts,
  route-directions) with owned shapes.
- ✅ Live `/v1/predictions/stream` emits **owned** Arrival SSE events (reshaped
  from MBTA's upstream stream, key server-side), no MBTA JSON:API on the wire.
- ✅ iOS app + widget repointed here; the MBTA key no longer ships in the app.
- ✅ **App Attest** at the edge (opt-in, `APP_ATTEST_ENABLED`), proves requests
  come from the real app; `/healthz` + the attest endpoints stay open. See
  `internal/attest`.
- ✅ **Ingress route** (`transit.<host>`) wired in `ingress.tf` (Envoy Gateway +
  cert-manager), with the netpol gateway-ingress rule in place.
- ✅ **Kafka-fed hot cache** (**on by default**, `HOT_CACHE_ENABLED`), serves
  `/v1/predictions` from the platform's own `mbta-raw-predictions` stream so the
  app's reads are served by the platform, not by proxying MBTA per request. Falls
  back to the MBTA proxy on a miss (cold start, or a stop the stream doesn't
  cover), so it can never return less than the proxy would. See `internal/hotcache`.

## Configuration notes

- **App Attest** (opt-in, off by default): set `APP_ATTEST_ENABLED=true` and
  `APP_ATTEST_APP_ID` to `<TeamID>.<bundleID>`; flip the app's Info.plist
  `AppAttestEnabled` to true. Requires a physical iOS device
  (`DCAppAttestService` is unsupported in the Simulator); the widget is not
  attested (documented caveat).
- **Hot cache** (on by default in-cluster): `KAFKA_BROKERS` /
  `KAFKA_TOPIC_PREDICTIONS` already point at the platform Kafka; each replica
  consumes the full stream under a unique group id and rebuilds its own state.
  Set `HOT_CACHE_ENABLED=false` to always proxy MBTA (e.g. local dev with no
  Kafka, `scripts/dev-up.sh` does this). Note: only `/v1/predictions` is
  cache-served; the live `/v1/predictions/stream` SSE still reshapes MBTA's
  stream directly.
