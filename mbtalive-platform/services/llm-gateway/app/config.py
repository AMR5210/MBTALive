import os
from dataclasses import dataclass


def _env(key: str, default: str) -> str:
    return os.environ.get(key, default)


def _env_int(key: str, default: int) -> int:
    try:
        return int(os.environ.get(key, default))
    except ValueError:
        return default


@dataclass(frozen=True)
class Config:
    kafka_bootstrap_servers: str
    topic_alerts: str
    topic_delay_events: str
    topic_notifications: str

    llm_provider: str
    aws_region: str
    bedrock_model_id: str
    gemini_api_key: str
    gemini_model: str

    # Pattern detection: how many delay-events on the same route+direction
    # within the window trigger a notification, and how long to suppress
    # re-triggering once one fires.
    pattern_window_seconds: int
    pattern_min_events: int
    pattern_cooldown_seconds: int

    http_addr: str
    http_port: int
    otlp_endpoint: str


def load() -> Config:
    return Config(
        kafka_bootstrap_servers=_env("KAFKA_BOOTSTRAP_SERVERS", "localhost:9092"),
        topic_alerts=_env("KAFKA_TOPIC_ALERTS", "mbta-raw-alerts"),
        topic_delay_events=_env("KAFKA_TOPIC_DELAY_EVENTS", "mbta-delay-events"),
        topic_notifications=_env("KAFKA_TOPIC_NOTIFICATIONS", "mbta-notifications"),
        # Code-level default is "template" - zero-config, zero-network, can
        # never fail to start or accidentally call a paid/rate-limited API.
        # The runtime default is set explicitly in k8s/deployment.yaml's
        # ConfigMap.
        llm_provider=_env("LLM_PROVIDER", "template"),
        aws_region=_env("AWS_REGION", "us-east-1"),
        bedrock_model_id=_env("BEDROCK_MODEL_ID", "us.amazon.nova-lite-v1:0"),
        gemini_api_key=_env("GEMINI_API_KEY", ""),
        gemini_model=_env("GEMINI_MODEL", "gemini-2.0-flash"),
        pattern_window_seconds=_env_int("PATTERN_WINDOW_SECONDS", 900),
        pattern_min_events=_env_int("PATTERN_MIN_EVENTS", 3),
        pattern_cooldown_seconds=_env_int("PATTERN_COOLDOWN_SECONDS", 600),
        http_addr=_env("HTTP_HOST", "0.0.0.0"),
        http_port=_env_int("HTTP_PORT", 8080),
        otlp_endpoint=_env("OTEL_EXPORTER_OTLP_ENDPOINT", "otel-collector.observability.svc.cluster.local:4317"),
    )
