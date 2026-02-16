"""JSON parsing helpers for the two topics this service consumes. Same
"duplicate the small contract, don't share Go internals" philosophy as the
other services: we read only the fields we need out of each message.

Unlike llm-gateway's parse_alert_envelope (which keeps only header/effect/etc.
for a generic summary), this one also extracts informed_entity and
active_period - the structured fields the matcher needs to decide relevance.
Those fields ride through ingestion untouched as part of resource.attributes
(ingestion passes MBTA's raw JSON:API attributes through verbatim).
"""

from __future__ import annotations

import json
from datetime import datetime

from .models import ActivePeriod, Alert, Commute, InformedEntity


def _parse_iso(value) -> datetime | None:
    if not value:
        return None
    try:
        return datetime.fromisoformat(str(value).replace("Z", "+00:00"))
    except (ValueError, TypeError):
        return None


def parse_alert_envelope(raw: bytes, route_key: str = "unrouted") -> Alert | None:
    """Parse an mbta-raw-alerts envelope into an Alert, or None if it isn't an
    alert worth acting on (a remove event, or missing the header). `route_key`
    is the Kafka message key (the alert's primary route)."""
    try:
        envelope = json.loads(raw)
    except (json.JSONDecodeError, TypeError):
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

    entities = []
    for raw_entity in attrs.get("informed_entity") or []:
        if not isinstance(raw_entity, dict):
            continue
        direction = raw_entity.get("direction_id")
        entities.append(
            InformedEntity(
                route_id=raw_entity.get("route"),
                stop_id=raw_entity.get("stop"),
                direction_id=direction if isinstance(direction, int) else None,
            )
        )

    periods = []
    for raw_period in attrs.get("active_period") or []:
        if not isinstance(raw_period, dict):
            continue
        periods.append(
            ActivePeriod(
                start=_parse_iso(raw_period.get("start")),
                end=_parse_iso(raw_period.get("end")),
            )
        )

    return Alert(
        alert_id=str(resource.get("id") or ""),
        route_key=envelope.get("route_id") or route_key,
        header=header,
        description=attrs.get("description") or "",
        effect=attrs.get("effect") or "UNKNOWN_EFFECT",
        cause=attrs.get("cause") or "UNKNOWN_CAUSE",
        severity=attrs.get("severity") if isinstance(attrs.get("severity"), int) else 0,
        informed_entities=tuple(entities),
        active_periods=tuple(periods),
        ingested_at=envelope.get("ingested_at"),
    )


def parse_commute_message(key: bytes | None, value: bytes | None) -> tuple[str, Commute | None] | None:
    """Parse one mbta-commutes message into (commute_id, commute-or-None).
    A None commute means delete (either a compaction tombstone with a null
    value, or an explicit {"event_type": "delete"} envelope). Returns None only
    when the message is unusable (no key, or malformed value)."""
    if key is None:
        return None
    commute_id = key.decode() if isinstance(key, bytes) else str(key)

    # Tombstone: compaction's delete marker.
    if value is None:
        return commute_id, None

    try:
        envelope = json.loads(value)
    except (json.JSONDecodeError, TypeError):
        return None

    if envelope.get("event_type") == "delete" or not envelope.get("commute"):
        return commute_id, None

    commute = _parse_commute(envelope["commute"])
    if commute is None:
        return None
    return commute_id, commute


def _parse_commute(data: dict) -> Commute | None:
    try:
        active_days = frozenset(int(d) for d in (data.get("active_days") or []))
        return Commute(
            id=str(data["id"]),
            user_id=str(data["user_id"]),
            route_id=str(data["route_id"]),
            route_name=str(data.get("route_name") or ""),
            stop_id=str(data.get("stop_id") or ""),
            stop_name=str(data.get("stop_name") or ""),
            direction_id=int(data["direction_id"]),
            direction_name=str(data.get("direction_name") or ""),
            arrival_hour=int(data["arrival_hour"]),
            arrival_minute=int(data["arrival_minute"]),
            total_travel_minutes=int(data.get("total_travel_minutes") or 0),
            notify_minutes_before=int(data.get("notify_minutes_before") or 0),
            active_days=active_days,
            is_enabled=bool(data.get("is_enabled", True)),
        )
    except (KeyError, ValueError, TypeError):
        return None
