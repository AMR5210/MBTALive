"""Command commute-notifier turns service alerts into *personalized* rider
notifications. Two consumer threads share one in-memory commute cache and one
LLMProvider:

  * hydrator  - consumes the compacted mbta-commutes topic and materializes a
                local cache of every rider's saved commute.
  * matcher   - consumes mbta-raw-alerts; for each alert it deterministically
                finds the affected commutes (matcher.py), builds a grounded
                fact bundle (enrich.py), asks the provider to phrase it, and
                publishes one per-user notification to mbta-notifications.

The decision of *who* is affected is pure code; the LLM only phrases the
result. Swapping providers is a one-line change in providers/__init__.py.
Delivery to devices (mbta-notifications -> APNs) is a separate bridge, out of
scope here - same handoff contract as llm-gateway.
"""

from __future__ import annotations

import json
import logging
import socket
import threading
import time
import uuid
from datetime import datetime
from http.server import BaseHTTPRequestHandler, HTTPServer
from zoneinfo import ZoneInfo

from confluent_kafka import Consumer, Producer
from opentelemetry import metrics, trace

from . import config, telemetry
from .commute_cache import CommuteCache
from .matcher import find_matched_commutes
from .pipeline import synthesize_for
from .providers import get_provider
from .wire import parse_alert_envelope, parse_commute_message

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s %(message)s")
logger = logging.getLogger("commute-notifier")

tracer = trace.get_tracer("mbtalive/commute-notifier")


def _make_consumer(cfg: config.Config, group_id: str, offset_reset: str = "latest") -> Consumer:
    return Consumer(
        {
            "bootstrap.servers": cfg.kafka_bootstrap_servers,
            "group.id": group_id,
            "auto.offset.reset": offset_reset,
            "enable.auto.commit": False,
        }
    )


def _make_producer(cfg: config.Config) -> Producer:
    return Producer({"bootstrap.servers": cfg.kafka_bootstrap_servers})


def _publish_notification(
    producer: Producer, topic: str, user_id: str, route_id: str, kind: str, text: str
) -> None:
    """Publish one personalized notification. Keyed by user_id so a rider's
    notifications land on the same partition (in-order per rider) for whatever
    push bridge consumes this next."""
    payload = json.dumps(
        {
            "user_id": user_id,
            "route_id": route_id,
            "kind": kind,
            "text": text,
            "generated_at": time.time(),
        }
    )
    producer.produce(topic, key=user_id.encode(), value=payload.encode(), headers=telemetry.inject_headers())
    producer.poll(0)


def run_commute_hydrator(cfg: config.Config, cache: CommuteCache, stop_event: threading.Event) -> None:
    """Materialize the commute cache from the compacted mbta-commutes topic.
    Uses a unique consumer group per process so every restart replays the whole
    compacted log from the beginning and rebuilds full state."""
    group_id = f"commute-notifier-hydrator-{socket.gethostname()}-{uuid.uuid4().hex[:8]}"
    consumer = _make_consumer(cfg, group_id, offset_reset="earliest")
    consumer.subscribe([cfg.topic_commutes])
    logger.info("commute hydrator consuming %s (group %s)", cfg.topic_commutes, group_id)

    try:
        while not stop_event.is_set():
            msg = consumer.poll(1.0)
            if msg is None:
                continue
            if msg.error():
                logger.error("kafka error (commutes): %s", msg.error())
                continue

            parsed = parse_commute_message(msg.key(), msg.value())
            if parsed is None:
                continue
            commute_id, commute = parsed
            if commute is None:
                cache.delete(commute_id)
            else:
                cache.upsert(commute)
    finally:
        consumer.close()


def run_alert_matcher(cfg: config.Config, cache: CommuteCache, stop_event: threading.Event) -> None:
    provider = get_provider(cfg)
    consumer = _make_consumer(cfg, "commute-notifier-alerts")
    producer = _make_producer(cfg)
    consumer.subscribe([cfg.topic_alerts])
    logger.info("alert matcher consuming %s", cfg.topic_alerts)

    tz = ZoneInfo(cfg.timezone)

    meter = metrics.get_meter("mbtalive/commute-notifier")
    invoke_latency = meter.create_histogram(
        "commute_notifier_invoke_latency_seconds", description="LLM provider call latency"
    )
    e2e_latency = meter.create_histogram(
        "mbtalive_e2e_latency_seconds", description="Time from MBTA event ingestion to a generated notification"
    )
    matched_counter = meter.create_counter(
        "commute_notifier_matched_total", description="Commutes matched to an alert"
    )
    sent_counter = meter.create_counter(
        "commute_notifier_notifications_total", description="Personalized notifications published"
    )

    # (alert_id, commute_id) -> monotonic timestamp of last notification, so an
    # alert "update" re-flowing the same id doesn't re-ping the same rider
    # within the cooldown.
    recently_notified: dict[tuple[str, str], float] = {}

    try:
        while not stop_event.is_set():
            msg = consumer.poll(1.0)
            if msg is None:
                continue
            if msg.error():
                logger.error("kafka error (alerts): %s", msg.error())
                continue

            ctx = telemetry.extract_context(msg.headers())
            with tracer.start_as_current_span("commute-notifier.match-alert", context=ctx):
                route_key = msg.key().decode() if msg.key() else "unrouted"
                alert = parse_alert_envelope(msg.value(), route_key)
                if alert is not None:
                    try:
                        now = datetime.now(tz)
                        _prune_dedup(recently_notified, cfg.dedup_cooldown_seconds)
                        matches = find_matched_commutes(alert, cache.snapshot(), now)
                        matched_counter.add(len(matches))

                        for commute in matches:
                            key = (alert.alert_id, commute.id)
                            if key in recently_notified:
                                continue

                            start = time.monotonic()
                            text = synthesize_for(provider, alert, commute, now)
                            invoke_latency.record(
                                time.monotonic() - start, {"provider": cfg.llm_provider}
                            )

                            _publish_notification(
                                producer,
                                cfg.topic_notifications,
                                commute.user_id,
                                commute.route_id,
                                "commute_impact",
                                text,
                            )
                            recently_notified[key] = time.monotonic()
                            sent_counter.add(1)
                            logger.info("commute impact for user %s: %s", commute.user_id, text)

                        ingested_ts = _parse_iso(alert.ingested_at)
                        if matches and ingested_ts is not None:
                            e2e_latency.record(time.time() - ingested_ts, {"stage": "commute-notifier"})
                    except Exception:
                        logger.exception("failed to process alert %s", alert.alert_id)
            consumer.commit(msg)
    finally:
        consumer.close()
        producer.flush(5)


def _prune_dedup(recently_notified: dict, cooldown_seconds: int) -> None:
    cutoff = time.monotonic() - cooldown_seconds
    stale = [k for k, ts in recently_notified.items() if ts < cutoff]
    for k in stale:
        del recently_notified[k]


def _parse_iso(value) -> float | None:
    if not value:
        return None
    try:
        return datetime.fromisoformat(str(value).replace("Z", "+00:00")).timestamp()
    except (ValueError, TypeError):
        return None


class _HealthHandler(BaseHTTPRequestHandler):
    def do_GET(self):  # noqa: N802 - required method name for BaseHTTPRequestHandler
        if self.path == "/healthz":
            self.send_response(200)
            self.end_headers()
            self.wfile.write(b"ok")
        else:
            self.send_response(404)
            self.end_headers()

    def log_message(self, format, *args):  # noqa: A002 - suppress default request logging
        pass


def serve_health(cfg: config.Config) -> None:
    server = HTTPServer((cfg.http_addr, cfg.http_port), _HealthHandler)
    logger.info("health endpoint listening on %s:%d", cfg.http_addr, cfg.http_port)
    server.serve_forever()


def main() -> None:
    cfg = config.load()
    telemetry.setup("mbtalive-commute-notifier", cfg.otlp_endpoint)
    cache = CommuteCache()
    stop_event = threading.Event()

    threads = [
        threading.Thread(target=run_commute_hydrator, args=(cfg, cache, stop_event), daemon=True),
        threading.Thread(target=run_alert_matcher, args=(cfg, cache, stop_event), daemon=True),
        threading.Thread(target=serve_health, args=(cfg,), daemon=True),
    ]
    for t in threads:
        t.start()

    try:
        while True:
            time.sleep(1)
    except KeyboardInterrupt:
        logger.info("shutting down")
        stop_event.set()


if __name__ == "__main__":
    main()
