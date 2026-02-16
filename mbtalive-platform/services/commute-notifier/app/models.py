"""Wire/domain types shared across the pure logic (matcher, enrich) and the
Kafka-facing code. Stdlib-only dataclasses so the matcher and enrich modules
import nothing heavy and stay unit-testable without Kafka, boto3, or OTel
installed - same "test the business logic in isolation" approach as
llm-gateway's pattern_tracker.
"""

from __future__ import annotations

from dataclasses import dataclass
from datetime import datetime


@dataclass(frozen=True)
class InformedEntity:
    """One affected entity from an MBTA alert's informed_entity[] array.
    Any field may be absent: a line-wide alert has route set but no stop or
    direction; direction_id None means the alert affects both directions."""

    route_id: str | None
    stop_id: str | None
    direction_id: int | None


@dataclass(frozen=True)
class ActivePeriod:
    """One [start, end] window an alert is in effect. end is None for an
    open-ended ("until further notice") alert."""

    start: datetime | None
    end: datetime | None


@dataclass(frozen=True)
class Alert:
    alert_id: str
    route_key: str  # Kafka partition key (first informed route, or "unrouted")
    header: str
    description: str
    effect: str
    cause: str
    severity: int
    informed_entities: tuple[InformedEntity, ...]
    active_periods: tuple[ActivePeriod, ...]
    ingested_at: str | None


@dataclass(frozen=True)
class Commute:
    """A rider's saved commute, as materialized from the mbta-commutes topic.
    active_days uses ISO weekday numbering (Monday=1 ... Sunday=7), matching
    the iOS app's Weekday rawValues and Python's datetime.isoweekday()."""

    id: str
    user_id: str
    route_id: str
    route_name: str
    stop_id: str
    stop_name: str
    direction_id: int
    direction_name: str
    arrival_hour: int
    arrival_minute: int
    total_travel_minutes: int
    notify_minutes_before: int
    active_days: frozenset[int]
    is_enabled: bool
