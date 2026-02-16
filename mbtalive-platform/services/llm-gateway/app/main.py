"""Command llm-gateway consumes mbta-raw-alerts (summarize) and
mbta-delay-events (pattern-detect + explain), and publishes AI-generated
notification text to mbta-notifications. Two consumer threads, one shared
LLMProvider - swapping providers is a one-line change in providers/__init__.py,
never anything in this file.
"""

import json
import logging
import threading
import time
from datetime import datetime
from http.server import BaseHTTPRequestHandler, HTTPServer

from confluent_kafka import Consumer, Producer
from opentelemetry import metrics, trace

from . import config, telemetry
from .pattern_tracker import DelayObservation, PatternTracker
from .providers import get_provider
from .wire import parse_alert_envelope, parse_delay_event

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s %(message)s")
logger = logging.getLogger("llm-gateway")

tracer = trace.get_tracer("mbtalive/llm-gateway")


def _parse_iso(value) -> float | None:
    """MBTA/Go timestamps arrive as RFC3339 strings; returns a unix epoch
    float suitable for latency math, or None if absent/unparseable."""
    if not value:
        return None
    try:
        return datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp()
    except (ValueError, TypeError):
        return None


def _make_consumer(cfg: config.Config, group_id: str) -> Consumer:
    return Consumer(
        {
            "bootstrap.servers": cfg.kafka_bootstrap_servers,
            "group.id": group_id,
            "auto.offset.reset": "latest",
            "enable.auto.commit": False,
        }
    )


def _make_producer(cfg: config.Config) -> Producer:
    return Producer({"bootstrap.servers": cfg.kafka_bootstrap_servers})


def _publish_notification(producer: Producer, topic: str, route_id: str, kind: str, text: str) -> None:
    payload = json.dumps({"route_id": route_id, "kind": kind, "text": text, "generated_at": time.time()})
    producer.produce(topic, key=route_id.encode(), value=payload.encode(), headers=telemetry.inject_headers())
    producer.poll(0)


def run_alert_summarizer(cfg: config.Config, stop_event: threading.Event) -> None:
    provider = get_provider(cfg)
    consumer = _make_consumer(cfg, "llm-gateway-alerts")
    producer = _make_producer(cfg)
    consumer.subscribe([cfg.topic_alerts])
    logger.info("alert summarizer consuming %s", cfg.topic_alerts)

    meter = metrics.get_meter("mbtalive/llm-gateway")
    invoke_latency = meter.create_histogram(
        "llm_gateway_invoke_latency_seconds", description="LLM provider call latency, by provider and kind"
    )
    e2e_latency = meter.create_histogram(
        "mbtalive_e2e_latency_seconds", description="Time from MBTA event ingestion to a generated notification"
    )

    try:
        while not stop_event.is_set():
            msg = consumer.poll(1.0)
            if msg is None:
                continue
            if msg.error():
                logger.error("kafka error: %s", msg.error())
                continue

            ctx = telemetry.extract_context(msg.headers())
            with tracer.start_as_current_span("llm-gateway.summarize-alert", context=ctx):
                alert = parse_alert_envelope(msg.value())
                if alert is not None:
                    ingested_at = alert.pop("ingested_at", None)
                    try:
                        start = time.monotonic()
                        summary = provider.summarize_alert(**alert)
                        invoke_latency.record(time.monotonic() - start, {"provider": cfg.llm_provider, "kind": "alert_summary"})

                        route_id = msg.key().decode() if msg.key() else "unrouted"
                        _publish_notification(producer, cfg.topic_notifications, route_id, "alert_summary", summary)
                        logger.info("alert summarized: %s", summary)

                        ingested_ts = _parse_iso(ingested_at)
                        if ingested_ts is not None:
                            e2e_latency.record(time.time() - ingested_ts, {"stage": "llm-gateway"})
                    except Exception:
                        logger.exception("failed to summarize alert")
            consumer.commit(msg)
    finally:
        consumer.close()
        producer.flush(5)


def run_delay_pattern_detector(cfg: config.Config, stop_event: threading.Event) -> None:
    provider = get_provider(cfg)
    tracker = PatternTracker(cfg.pattern_window_seconds, cfg.pattern_min_events, cfg.pattern_cooldown_seconds)
    consumer = _make_consumer(cfg, "llm-gateway-delays")
    producer = _make_producer(cfg)
    consumer.subscribe([cfg.topic_delay_events])
    logger.info("delay pattern detector consuming %s", cfg.topic_delay_events)

    meter = metrics.get_meter("mbtalive/llm-gateway")
    invoke_latency = meter.create_histogram(
        "llm_gateway_invoke_latency_seconds", description="LLM provider call latency, by provider and kind"
    )
    e2e_latency = meter.create_histogram(
        "mbtalive_e2e_latency_seconds", description="Time from MBTA event ingestion to a generated notification"
    )

    try:
        while not stop_event.is_set():
            msg = consumer.poll(1.0)
            if msg is None:
                continue
            if msg.error():
                logger.error("kafka error: %s", msg.error())
                continue

            ctx = telemetry.extract_context(msg.headers())
            with tracer.start_as_current_span("llm-gateway.detect-delay-pattern", context=ctx):
                event = parse_delay_event(msg.value())
                if event is not None:
                    observation = DelayObservation(
                        route_id=event["route_id"],
                        direction_id=event["direction_id"],
                        delay_seconds=event["delay_seconds"],
                        severity=event["severity"],
                        detected_at=time.time(),
                    )
                    alert = tracker.observe(observation)
                    if alert is not None:
                        try:
                            start = time.monotonic()
                            text = provider.explain_delay_pattern(
                                route_id=alert.route_id,
                                direction_id=alert.direction_id,
                                event_count=alert.event_count,
                                avg_delay_seconds=alert.avg_delay_seconds,
                                worst_severity=alert.worst_severity,
                            )
                            invoke_latency.record(
                                time.monotonic() - start, {"provider": cfg.llm_provider, "kind": "delay_prediction"}
                            )

                            _publish_notification(producer, cfg.topic_notifications, alert.route_id, "delay_prediction", text)
                            logger.info("delay pattern notification: %s", text)

                            ingested_ts = _parse_iso(event.get("ingested_at"))
                            if ingested_ts is not None:
                                e2e_latency.record(time.time() - ingested_ts, {"stage": "llm-gateway"})
                        except Exception:
                            logger.exception("failed to explain delay pattern")
            consumer.commit(msg)
    finally:
        consumer.close()
        producer.flush(5)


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
    telemetry.setup("mbtalive-llm-gateway", cfg.otlp_endpoint)
    stop_event = threading.Event()

    threads = [
        threading.Thread(target=run_alert_summarizer, args=(cfg, stop_event), daemon=True),
        threading.Thread(target=run_delay_pattern_detector, args=(cfg, stop_event), daemon=True),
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
