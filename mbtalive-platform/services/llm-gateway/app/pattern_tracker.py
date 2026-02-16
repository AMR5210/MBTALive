"""Detects a *pattern* of delays worth an AI-generated notification, rather
than reacting to every single delay-event (which would be noisy and mostly
redundant with what riders already see in the app). Dependency-free - no
Kafka, no boto3 - so it's unit-testable the same way delay-detector's
Evaluate() and sink-writer's ShouldRecordArrival() are.
"""

from collections import defaultdict, deque
from dataclasses import dataclass


@dataclass(frozen=True)
class DelayObservation:
    route_id: str
    direction_id: int
    delay_seconds: int
    severity: str
    detected_at: float  # unix timestamp


@dataclass(frozen=True)
class PatternAlert:
    route_id: str
    direction_id: int
    event_count: int
    avg_delay_seconds: float
    worst_severity: str


_SEVERITY_RANK = {"minor": 0, "major": 1}


class PatternTracker:
    def __init__(self, window_seconds: int, min_events: int, cooldown_seconds: int):
        self._window_seconds = window_seconds
        self._min_events = min_events
        self._cooldown_seconds = cooldown_seconds
        self._events: dict[tuple[str, int], deque[DelayObservation]] = defaultdict(deque)
        self._last_alert_at: dict[tuple[str, int], float] = {}

    def observe(self, event: DelayObservation) -> PatternAlert | None:
        key = (event.route_id, event.direction_id)
        window = self._events[key]
        window.append(event)

        cutoff = event.detected_at - self._window_seconds
        while window and window[0].detected_at < cutoff:
            window.popleft()

        if len(window) < self._min_events:
            return None

        last_alert = self._last_alert_at.get(key)
        if last_alert is not None and event.detected_at - last_alert < self._cooldown_seconds:
            return None

        self._last_alert_at[key] = event.detected_at
        avg_delay = sum(e.delay_seconds for e in window) / len(window)
        worst = max((e.severity for e in window), key=lambda s: _SEVERITY_RANK.get(s, 0))
        return PatternAlert(
            route_id=event.route_id,
            direction_id=event.direction_id,
            event_count=len(window),
            avg_delay_seconds=avg_delay,
            worst_severity=worst,
        )
