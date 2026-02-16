# account-service

Identity and per-user data for the platform: verifies Sign in with Apple /
Google identity tokens, issues this service's own session JWTs, and owns the
one piece of state that actually needs a user account behind it - synced
commute reminders.

## What login unlocks (and what it doesn't)

Arrivals, Insights, and Ask MBTALive all work with zero login, exactly as
before this service existed. Commutes were previously 100% local - a JSON
blob in `UserDefaults` (see `MBTALive/MBTALive/CommuteManager.swift`), which
means reinstalling the app or switching devices loses every saved commute.
Signing in is what fixes that: once logged in, `GET/POST/PUT/DELETE
/v1/commutes` becomes the source of truth, synced across whichever devices
are signed into the same account. Logged-out behavior is untouched - this
is additive, not a gate in front of the rest of the app.

## Why one service, not "auth-service" + "commute-sync-api"

Identity and commute data were considered as two separate services and
folded into one. The concrete tests for splitting a service out - materially
different scaling needs, an independent release cadence, or a demonstrated
blast-radius risk - don't hold here: commute CRUD and token issuance are
both low-volume per-user operations with no distinct scaling profile, this
is a single-developer project with no independent release train per
concern, and the "a commute bug could take down login" blast-radius argument
has no second consumer of auth today to actually protect. Named
`account-service`, not `auth-service`, so the name doesn't undersell what it
owns - same reasoning `insights-api`, `sink-writer`, and `delay-detector` are
each named for what they actually do.

## Why native token verification, not a redirect-based OAuth broker

Self-hosting an OAuth2/OIDC server (ORY Hydra, Dex) was the first design
considered, since it matches this platform's "self-host, keep it portable" philosophy
elsewhere (Strimzi for Kafka, kube-prometheus-stack for metrics). It doesn't fit here: Hydra/Dex are
built around the browser-redirect OAuth flow, and native "Sign in with
Apple"/"Sign in with Google" buttons on iOS don't redirect - the SDK hands
the app a provider-signed identity token directly. Routing that through a
redirect broker would mean giving up the native SDK buttons for an embedded
web view, which is both worse UX and not how production apps do this.

What this service does instead is the same pattern Firebase Auth, AWS
Cognito, and Auth0 sell as a managed product, self-hosted at a scale that
fits one app: verify the provider's token against the provider's own JWKS
(`internal/identity`), then mint a session token signed by a key only this
service holds (`internal/token`). Downstream verification (this service's
own commute endpoints today, anything else later) checks against *this*
issuer's key - Apple's and Google's signing keys are never trusted past the
login step itself.

## Session design

- **RS256, not an HMAC shared secret** - the public verification key can be
  published (`GET /.well-known/jwks.json`) without also handing out the
  ability to mint tokens.
- **Short-lived access tokens (15m default), long-lived refresh tokens (30d
  default)** - the access token is what every request actually carries;
  losing one is a 15-minute problem, not a 30-day one.
- **Refresh tokens are single-use and rotated** - `internal/account`'s
  `ConsumeRefreshToken` is one atomic check-and-mark database statement
  (`UPDATE ... WHERE revoked_at IS NULL AND expires_at > now() RETURNING
  user_id`), not a separate lookup then a separate revoke. That matters:
  two concurrent requests presenting the same stolen/replayed token can't
  both read "still valid" before either write lands.
- **Refresh tokens are stored hashed (SHA-256), never raw** - a leaked
  database row is useless without also breaking SHA-256. A slow password
  hash (bcrypt/argon2) isn't needed here because the input is a 32-byte
  CSPRNG value, not a human-chosen password - there's no low-entropy space
  worth slowing an attacker down against.

## Commute sync model: write-through, not offline queue + merge

Once logged in, every commute change goes straight to `account-service`
immediately - there's no local edit queue and no CRDT/vector-clock conflict
resolution. This is a deliberate scope decision, not an oversight: a single
user editing from at most a handful of devices doesn't need the complexity
of real offline-first sync, and building it here would be solving a problem
this app doesn't have. If a write fails (no network), the edit doesn't
apply and the local cache still reflects the last state the server
confirmed - never a phantom local-only edit that later "wins" against the
server.

Commute IDs are client-generated (the iOS app already creates a UUID
on-device for every commute - see `CommuteModel.swift` - logged in or not),
so `CreateCommute` is idempotent for the id's actual owner (a retried
request must succeed, not conflict) and returns `409` only if that id
already belongs to a *different* user. `UpdateCommute`/`DeleteCommute`
return `404` for both "doesn't exist" and "belongs to someone else" -
deliberately not distinguishing the two, so this API never confirms another
user's data exists.

## What you still have to configure yourself

This service can't register your app with Apple or Google - that's a
one-time step in the Apple Developer portal (a Services ID / bundle ID) and
Google Cloud Console (an OAuth 2.0 client ID), same category as this
platform never running `terraform apply` on your behalf or generating your
MBTA API key. Once you have them:

- Set `APPLE_AUDIENCE` / `GOOGLE_AUDIENCE` in `k8s/deployment.yaml`'s
  ConfigMap to those values.
- Leaving either blank disables that provider's login route at startup
  (see `main.go`) rather than starting up misconfigured and silently unable
  to verify anything from that provider - the same "fail loud, not silent"
  choice this platform makes elsewhere (e.g. `llm-gateway`'s provider
  factory).

The JWT signing keypair, by contrast, *is* generated for you -
`terraform/modules/platform/account-service.tf`'s `tls_private_key`
resource, delivered as a Secret, the same pattern as `redis.tf`'s
`random_password`.

## Testing

Every crypto- and security-relevant piece is tested against a real
primitive, not an assumed-correct mock:

- `internal/token`: mint/verify round-trip, expiry (via an injectable
  clock, not a real sleep), rejection of tokens signed by a different key,
  garbage input.
- `internal/identity`: a real `httptest` server serving a real JWKS
  document (via the same `jwkutil` marshaller `internal/token` uses for its
  own JWKS endpoint) stands in for Apple/Google, with self-signed test
  tokens verifying that audience/issuer/expiry/signature checks are all
  actually enforced - not just that valid input is accepted.
- `internal/account`: the full login -> session -> authenticated-CRUD
  request path, using a real `token.Issuer` (an in-memory generated RSA
  key) plus a fake `Store`/`ProviderVerifier` for the parts that would
  otherwise need live Postgres or a live Apple/Google request - including
  refresh-token rotation (old token verified dead after use) and
  cross-user isolation (one user's commute is a 404, not a 403, to another
  user).

## Schema migrations

`internal/store/migrations/` is applied on every startup via
[golang-migrate](https://github.com/golang-migrate/migrate), tracked in a
`schema_migrations` table it manages - same mechanism as `sink-writer`, and
for the same reason: a `CREATE TABLE IF NOT EXISTS` file re-run on
every pod start has no version history and no way back out of a bad change
against live data. Each change is a numbered `NNNN_description.up.sql` /
`.down.sql` pair (`0001_init.up.sql` / `0001_init.down.sql` today).

Rolling back isn't something the service does to itself automatically -
that stays a deliberate operator action, run from wherever the `migrate`
CLI has network access to Postgres and a checkout of this repo. Note the
`pgx5://` scheme, not `postgres://` - that's what selects golang-migrate's
pgx/v5 driver package, the same one `Store.Migrate` uses in-process:

```sh
migrate -source "file://internal/store/migrations" \
  -database "${POSTGRES_DSN/postgres:\/\//pgx5:\/\/}" down 1
```

## Running locally

```sh
go test ./...
JWT_PRIVATE_KEY_PEM="$(openssl genrsa 2048)" go run .
```

## Reaching this from outside the cluster

Cluster-internal (ClusterIP) by default - `kubectl -n mbtalive port-forward
svc/account-service 8081:8080` for local iOS testing, same as every other
service in this platform. A real Ingress + TLS exists as an opt-in:
`terraform/modules/platform/ingress.tf` (`ingress_enabled = true`) puts this
behind Envoy Gateway (Gateway API) + cert-manager at
`https://account.<ingress_hostname>` - off by default since it provisions a
real cloud LoadBalancer the moment it's applied.
