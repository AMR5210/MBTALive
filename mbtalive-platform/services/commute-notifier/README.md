# commute-notifier

Turns MBTA service alerts into **personalized** rider notifications: instead of
"the Green Line is delayed," it tells a specific rider "your Green-E commute is
affected, leave a little earlier." Where `llm-gateway` summarizes an alert once
for everyone, this service decides *who* an alert actually affects and phrases
the impact for each of them.

## How it works

Two consumer threads share one in-memory commute cache and one `LLMProvider`:

- **hydrator** (`run_commute_hydrator`), consumes the log-compacted
  `mbta-commutes` topic and materializes a local cache of every rider's saved
  commute. A unique consumer group per process means each restart replays the
  whole compacted log and rebuilds full state.
- **matcher** (`run_alert_matcher`), consumes `mbta-raw-alerts`. For each
  alert it:
  1. **matches** (`matcher.py`) the alert's `informed_entity` route/direction
     and `active_period` against the cached commutes, on the day and travel
     window that matter, pure, deterministic, no LLM.
  2. **enriches** (`enrich.py`) each match into a grounded fact bundle
     (line, direction, stop, effect/cause/severity, leave-by time).
  3. **synthesizes** one plain-English heads-up per rider via the provider.
  4. **publishes** it to `mbta-notifications`, keyed by `user_id`.

**Rules decide, the LLM only phrases.** The "is this rider affected?" decision
is deterministic and covered by unit tests (`tests/test_matcher.py`); the model
never decides relevance, only wording, so it can't hallucinate someone into a
notification.

## The provider boundary

Same seam as `llm-gateway`: `app/providers/base.py` defines `LLMProvider` with
one method, `personalize_alert(bundle)`. `BedrockProvider` (default,
IRSA-bound `bedrock:InvokeModel` on the Nova model, Nova Lite for cost) and
`TemplateProvider` (deterministic, zero-network, the code-level default) both
satisfy it. Selection lives only in `providers/__init__.py`.

`TemplateProvider` is also what makes the pipeline **deterministically
testable**: run with `LLM_PROVIDER=template`, inject an alert, and the output
notification is byte-stable, so integration tests assert plumbing without LLM
variance or Bedrock cost.

## Delivery is out of scope

Like `llm-gateway`, this service's handoff is the `mbta-notifications` topic.
Turning those messages into device pushes (an APNs bridge + device-token
registration) is a separate component.

## Scope notes

- Matching is **route + direction + time-window** level. Segment/stop-level
  precision (is the disruption between the rider's origin and destination) needs
  a destination stop the commute model doesn't carry yet, deferred.
- `baseline` (historical delay norm) and `live` (current predictions) are
  optional enrichment slots in the bundle, omitted when absent rather than
  faked. Wiring them in is the next increment, they're what let the message
  quantify impact ("expect ~10 extra min").
- Delay-cluster triggers (reusing `llm-gateway`'s pattern detection) are a
  fast-follow: they feed the same match → enrich → synthesize path.

## Config

Env vars (see `app/config.py`): `KAFKA_BOOTSTRAP_SERVERS`, `KAFKA_TOPIC_ALERTS`,
`KAFKA_TOPIC_COMMUTES`, `KAFKA_TOPIC_NOTIFICATIONS`, `LLM_PROVIDER`,
`AWS_REGION`, `BEDROCK_MODEL_ID`, `COMMUTE_TIMEZONE`, `DEDUP_COOLDOWN_SECONDS`,
`OTEL_EXPORTER_OTLP_ENDPOINT`.

## Tests

```
python3 -m unittest discover -s tests
```

Pure logic only (matcher, wire, cache, enrich, template provider), no Kafka,
boto3, or OTel needed to run them.
