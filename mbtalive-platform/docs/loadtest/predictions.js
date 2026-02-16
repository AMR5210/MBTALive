// k6 load test for transit-api's read path (/v1/predictions) - the MBTA-driven
// endpoint the app hits most. k6 reports p50/p90/p95/p99 automatically, and the
// thresholds below fail the run if the latency SLO is missed, so this doubles
// as a check, not just a benchmark.
//
// Run against a port-forwarded transit-api (or scripts/dev-up.sh on :8082):
//   kubectl -n mbtalive port-forward svc/transit-api 8082:8080
//   BASE_URL=http://localhost:8082 k6 run mbtalive-platform/docs/loadtest/predictions.js
//
// Tunables: VUS, DURATION, STOP_ID, ROUTE_ID (env vars).
import http from "k6/http";
import { check, sleep } from "k6";

const BASE = __ENV.BASE_URL || "http://localhost:8082";
const STOP = __ENV.STOP_ID || "place-nuniv";
const ROUTE = __ENV.ROUTE_ID || "Green-E";

export const options = {
  scenarios: {
    steady: {
      executor: "constant-vus",
      vus: Number(__ENV.VUS || 30),
      duration: __ENV.DURATION || "60s",
    },
  },
  thresholds: {
    // Mirrors the read-latency SLO in platform/observability/slo-alerts.yaml.
    // Most requests are served from the hot cache / fresh proxy cache; the tail
    // is bounded by MBTA_TIMEOUT (4s) + serve-stale-on-error.
    http_req_duration: ["p(50)<200", "p(95)<600", "p(99)<1000"],
    http_req_failed: ["rate<0.01"],
  },
};

export default function () {
  const res = http.get(`${BASE}/v1/predictions?stop_id=${STOP}&route_id=${ROUTE}`);
  check(res, { "status is 200": (r) => r.status === 200 });
  sleep(1);
}
