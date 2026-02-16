#!/usr/bin/env bash
# Inject the synthetic commute + alert into a running cluster and (optionally)
# watch the personalized notification come out. On-demand end-to-end test for
# the Kafka transport layer - the pure logic is already covered by the unit
# tests and testing/local_dryrun.py.
#
# Usage:
#   ./inject.sh                 # auto-detects the Kafka broker pod
#   ./inject.sh <kafka-pod>     # or pass it explicitly
#   NS=mbtalive ./inject.sh
#
# Order matters: the commute is published FIRST so the notifier's hydrator
# caches it, then (after a short pause) the alert.
set -euo pipefail

NS="${NS:-mbtalive}"
DIR="$(cd "$(dirname "$0")" && pwd)"
KAFKA_BIN="/opt/kafka/bin"
BOOTSTRAP="localhost:9092"

KAFKA_POD="${1:-}"
if [[ -z "$KAFKA_POD" ]]; then
  KAFKA_POD="$(kubectl -n "$NS" get pods -l strimzi.io/cluster=mbtalive \
    -o jsonpath='{.items[0].metadata.name}')"
fi
echo "Using Kafka pod: $KAFKA_POD (namespace $NS)"

commute_id="$(python3 -c "import json;print(json.load(open('$DIR/sample_commute.json'))['commute']['id'])")"
commute_json="$(python3 -c "import json;print(json.dumps(json.load(open('$DIR/sample_commute.json'))))")"
alert_route="$(python3 -c "import json;print(json.load(open('$DIR/sample_alert.json'))['route_id'])")"
alert_json="$(python3 -c "import json;print(json.dumps(json.load(open('$DIR/sample_alert.json'))))")"

produce() { # topic key value
  printf '%s\t%s\n' "$2" "$3" | kubectl -n "$NS" exec -i "$KAFKA_POD" -- \
    "$KAFKA_BIN/kafka-console-producer.sh" \
    --bootstrap-server "$BOOTSTRAP" --topic "$1" \
    --property parse.key=true --property "key.separator=	"
}

echo "1) publishing commute $commute_id -> mbta-commutes"
produce mbta-commutes "$commute_id" "$commute_json"

echo "   waiting 3s for the hydrator to cache it ..."
sleep 3

echo "2) publishing alert ($alert_route) -> mbta-raw-alerts"
produce mbta-raw-alerts "$alert_route" "$alert_json"

echo
echo "3) watching mbta-notifications for ~10s (expect a commute_impact for test-user-1) ..."
kubectl -n "$NS" exec -i "$KAFKA_POD" -- \
  "$KAFKA_BIN/kafka-console-consumer.sh" \
  --bootstrap-server "$BOOTSTRAP" --topic mbta-notifications \
  --from-beginning --property print.key=true --timeout-ms 10000 || true
