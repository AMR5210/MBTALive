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
    topic_commutes: str
    topic_notifications: str

    llm_provider: str
    aws_region: str
    bedrock_model_id: str
    gemini_api_key: str
    gemini_model: str

    # IANA timezone the commute windows and alert periods are reasoned about
    # in. MBTA is a single-timezone system, so this is effectively a constant,
    # but kept configurable rather than hard-coded.
    timezone: str

    # Suppress re-notifying the same (alert, commute) pair within this many
    # seconds. Alert "update" events re-flow the same alert id repeatedly;
    # without this every keystroke-level MBTA edit would re-ping the rider.
    dedup_cooldown_seconds: int

    http_addr: str
    http_port: int
    otlp_endpoint: str


def load() -> Config:
    return Config(
        kafka_bootstrap_servers=_env("KAFKA_BOOTSTRAP_SERVERS", "localhost:9092"),
        topic_alerts=_env("KAFKA_TOPIC_ALERTS", "mbta-raw-alerts"),
        topic_commutes=_env("KAFKA_TOPIC_COMMUTES", "mbta-commutes"),
        topic_notifications=_env("KAFKA_TOPIC_NOTIFICATIONS", "mbta-notifications"),
        # Code-level default is "template" - zero-config, zero-network, can
        # never fail to start or call a paid/rate-limited API. The deployed
        # default ("bedrock") is set explicitly in k8s/deployment.yaml, same
        # pattern as llm-gateway.
        llm_provider=_env("LLM_PROVIDER", "template"),
        aws_region=_env("AWS_REGION", "us-east-1"),
        bedrock_model_id=_env("BEDROCK_MODEL_ID", "us.amazon.nova-lite-v1:0"),
        gemini_api_key=_env("GEMINI_API_KEY", ""),
        gemini_model=_env("GEMINI_MODEL", "gemini-2.0-flash"),
        timezone=_env("COMMUTE_TIMEZONE", "America/New_York"),
        dedup_cooldown_seconds=_env_int("DEDUP_COOLDOWN_SECONDS", 3600),
        http_addr=_env("HTTP_HOST", "0.0.0.0"),
        http_port=_env_int("HTTP_PORT", 8080),
        otlp_endpoint=_env("OTEL_EXPORTER_OTLP_ENDPOINT", "otel-collector.observability.svc.cluster.local:4317"),
    )
