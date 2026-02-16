# Testing commute-notifier

Three layers, cheapest first. The first two run anywhere with no cluster; the
third exercises the real Kafka transport.

## 1. Unit tests (the logic)

```
cd services/commute-notifier
python3 -m unittest discover -s tests
```

Covers the matcher (route/direction/day/window), the wire parsers
(`informed_entity` extraction, commute upsert/tombstone), the cache, enrich,
the template provider (incl. a grounding guard), and the full
match→enrich→synthesize pipeline on `TemplateProvider`. No Kafka, boto3, or
OTel needed.

## 2. Local dry-run (the fixtures)

```
python3 testing/local_dryrun.py
```

Runs `sample_alert.json` + `sample_commute.json` through the real pipeline and
prints the notification. Proves the fixtures match (so the injection below
will too). Expected output:

```
MATCH - 1 notification(s):
{ "user_id": "test-user-1", "route_id": "Green-E", "kind": "commute_impact",
  "text": "Heads up: delay on Green Line E toward Medford/Tufts around your commute. Plan to leave by 8:15 AM." }
```

The sample alert has **no `active_period`** and the sample commute is active
**all 7 days**, so the match doesn't depend on the wall-clock time you inject.

## 3. Synthetic injection (the transport, on a cluster)

Run the notifier with the deterministic provider so output is byte-stable:
set `LLM_PROVIDER=template` in `commute-notifier-config` (or leave `bedrock`
to also exercise a real Bedrock call). Then:

```
cd services/commute-notifier/testing
./inject.sh                # auto-detects the Kafka broker pod
# or: NS=mbtalive ./inject.sh mbtalive-kafka-0
```

The script publishes the commute to `mbta-commutes` (keyed by commute id),
waits for the hydrator to cache it, publishes the alert to `mbta-raw-alerts`
(keyed by route), then tails `mbta-notifications`. You should see a message
keyed `test-user-1` with the `commute_impact` text.

### Doing it by hand

```
# pick the broker pod
kubectl -n mbtalive get pods -l strimzi.io/cluster=mbtalive

# 1) commute (key = commute id, TAB separator)
kubectl -n mbtalive exec -i <kafka-pod> -- /opt/kafka/bin/kafka-console-producer.sh \
  --bootstrap-server localhost:9092 --topic mbta-commutes \
  --property parse.key=true --property 'key.separator=	'
# paste:  11111111-1111-1111-1111-111111111111<TAB>{...sample_commute.json on one line...}

# 2) alert (key = route id)
kubectl -n mbtalive exec -i <kafka-pod> -- /opt/kafka/bin/kafka-console-producer.sh \
  --bootstrap-server localhost:9092 --topic mbta-raw-alerts \
  --property parse.key=true --property 'key.separator=	'
# paste:  Green-E<TAB>{...sample_alert.json on one line...}

# 3) watch the output
kubectl -n mbtalive exec -i <kafka-pod> -- /opt/kafka/bin/kafka-console-consumer.sh \
  --bootstrap-server localhost:9092 --topic mbta-notifications \
  --from-beginning --property print.key=true --timeout-ms 10000
```

### Also verify

- **Logs:** `kubectl -n mbtalive logs -l app=commute-notifier -f` — expect
  `commute impact for user test-user-1: ...`.
- **Metrics/traces:** the alert flows with a W3C `traceparent`, so the
  ingestion→notifier span chain and the `mbtalive_e2e_latency_seconds{stage=commute-notifier}`
  histogram show up in the observability stack. Counters:
  `commute_notifier_matched_total`, `commute_notifier_notifications_total`.
- **Negative check:** change `route` in `sample_alert.json` to `Red` and
  re-inject — no notification should be produced.
- **Dedup:** re-inject the same alert within `DEDUP_COOLDOWN_SECONDS` — no
  second notification for the same rider.

## Not covered here

Device delivery (APNs bridge) is a separate, deferred component — this service
stops at `mbta-notifications`.
