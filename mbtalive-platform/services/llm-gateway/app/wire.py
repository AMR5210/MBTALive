"""JSON parsing helpers for the two topics this service consumes. Minimal
(dict access, not full dataclasses mirroring the Go producers' wire types):
this service reads only a handful of fields out of each message - same
"duplicate the small contract, don't share Go internals" approach as
delay-detector and sink-writer, in Python's idiom.
"""

import json
from typing import Any


def parse_alert_envelope(raw: bytes) -> dict[str, Any] | None:
    """Returns the alert's relevant attributes, or None if this envelope
    isn't an alert worth summarizing (a remove event, or missing fields)."""
    try:
        envelope = json.loads(raw)
    except json.JSONDecodeError:
        return None

    if envelope.get("event_type") not in ("add", "update", "reset"):
        return None
    resource = envelope.get("resource")
    if not resource:
        return None

    attrs = resource.get("attributes") or {}
    header = attrs.get("header")
    if not header:
        return None

    return {
        "header": header,
        "description": attrs.get("description") or "",
        "effect": attrs.get("effect") or "UNKNOWN_EFFECT",
        "cause": attrs.get("cause") or "UNKNOWN_CAUSE",
        # Alerts flow ingestion -> llm-gateway directly (no delay-detector
        # hop), so this alone is enough to compute this path's e2e latency.
        "ingested_at": envelope.get("ingested_at"),
    }


def parse_delay_event(raw: bytes) -> dict[str, Any] | None:
    try:
        event = json.loads(raw)
    except json.JSONDecodeError:
        return None

    required = ("route_id", "direction_id", "delay_seconds", "severity", "detected_at")
    if not all(k in event for k in required):
        return None
    return event
