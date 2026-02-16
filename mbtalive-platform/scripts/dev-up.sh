#!/usr/bin/env bash
#
# dev-up.sh — start the backend services the MBTALive iOS app talks to, locally.
#
#   transit-api      :8082  arrivals + live SSE stream   (required)
#   insights-api     :8080  Insights tab + AI summary     (needs Postgres; AI needs AWS creds)
#   account-service  :8081  favorites / commute sync      (needs Postgres)
#
# Ports match the app's Info.plist defaults, so no app config change is needed.
# Each service runs in the background; logs stream to scripts/.dev/logs/.
# Press Ctrl-C to stop everything.
#
# Env overrides: APP_SECRETS, PG_CONTAINER, AWS_REGION, AWS_* (inherited for the
# insights AI summary), PGPASSWORD (inherited if your Postgres needs it).
set -euo pipefail

PLATFORM_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SERVICES="$PLATFORM_ROOT/services"
APP_SECRETS="${APP_SECRETS:-$PLATFORM_ROOT/../MBTALive/Secrets.xcconfig}"
PG_CONTAINER="${PG_CONTAINER:-mbtalive-pg}"

DEV_DIR="$PLATFORM_ROOT/scripts/.dev"
BIN="$DEV_DIR/bin"
LOGS="$DEV_DIR/logs"
mkdir -p "$BIN" "$LOGS"

pids=()
cleanup() {
  echo
  echo "Stopping services..."
  for p in "${pids[@]:-}"; do kill "$p" 2>/dev/null || true; done
  wait 2>/dev/null || true
  echo "Done."
}
trap 'exit 130' INT TERM
trap cleanup EXIT

# --- MBTA key (optional — transit-api runs on the rate-limited anonymous tier
#     without it). Pulled from the gitignored app Secrets.xcconfig. ------------
MBTA_API_KEY=""
if [[ -f "$APP_SECRETS" ]]; then
  MBTA_API_KEY="$(grep -E '^[[:space:]]*MBTA_API_KEY' "$APP_SECRETS" 2>/dev/null \
    | head -n1 | sed 's/.*=[[:space:]]*//' | tr -d '[:space:]' || true)"
fi
if [[ -z "$MBTA_API_KEY" ]]; then
  echo "WARN: MBTA_API_KEY not found in $APP_SECRETS — transit-api will use the anonymous (rate-limited) tier."
fi

# --- Postgres (insights-api + account-service). Best-effort dev container. ----
if command -v docker >/dev/null 2>&1; then
  if docker ps --format '{{.Names}}' 2>/dev/null | grep -qx "$PG_CONTAINER"; then
    echo "OK: Postgres container '$PG_CONTAINER' already running."
  elif docker ps -a --format '{{.Names}}' 2>/dev/null | grep -qx "$PG_CONTAINER"; then
    echo "Starting Postgres container '$PG_CONTAINER'..."
    docker start "$PG_CONTAINER" >/dev/null
  else
    echo "WARN: No '$PG_CONTAINER' container found — insights-api & account-service may fail to reach Postgres."
  fi
else
  echo "WARN: docker not found — skipping Postgres; insights-api & account-service may fail."
fi

# --- Persist a dev JWT signing key so account-service tokens survive restarts.-
JWT_KEY_FILE="$DEV_DIR/jwt_dev_key.pem"
if [[ ! -f "$JWT_KEY_FILE" ]]; then
  openssl genrsa -out "$JWT_KEY_FILE" 2048 2>/dev/null
fi

# start <service-dir> <port> [KEY=VAL ...]  — build then run in the background.
start() {
  local name="$1" port="$2"; shift 2
  echo "Building ${name}..."
  ( cd "$SERVICES/${name}" && go build -o "$BIN/${name}" . )
  echo "-> ${name} listening on :${port}   (log: scripts/.dev/logs/${name}.log)"
  ( cd "$SERVICES/${name}" && env "$@" "$BIN/${name}" ) >"$LOGS/${name}.log" 2>&1 &
  pids+=("$!")
}

# HOT_CACHE_ENABLED=false locally: the hot cache is on by default in-cluster,
# but there's no Kafka here, so keep transit-api proxying MBTA directly.
start transit-api     8082 HTTP_ADDR=:8082 HOT_CACHE_ENABLED=false MBTA_API_KEY="$MBTA_API_KEY"
start insights-api    8080 HTTP_ADDR=:8080 PGHOST=localhost AWS_REGION="${AWS_REGION:-us-east-1}"
start account-service 8081 HTTP_ADDR=:8081 PGHOST=localhost JWT_PRIVATE_KEY_PEM="$(cat "$JWT_KEY_FILE")"

echo
echo "All services started:  transit-api :8082 · insights-api :8080 · account-service :8081"
echo "Tail a log:  tail -f scripts/.dev/logs/<service>.log"
echo "Press Ctrl-C to stop everything."
wait
