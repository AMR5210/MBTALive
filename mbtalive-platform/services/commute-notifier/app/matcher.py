"""The core business logic in this service: given an MBTA alert and a rider's
commute, decide whether the alert actually affects that rider's trip.
Deterministic and dependency-free (stdlib only) - no Kafka, no LLM, no I/O -
exactly like llm-gateway's pattern_tracker.

Scope for v1 is route + direction + time-window matching:

  * the commute's route must appear in the alert's informed entities
  * if the informed entity names a direction, it must be the rider's direction
    (a direction-less entity is treated as affecting both directions)
  * the commute must be active on the given day (ISO weekday in active_days)
  * the alert's active period must overlap the rider's travel window that day
    (an alert with no active period is treated as in effect now)

Segment/stop-level precision (does the disruption fall between the rider's
origin and destination) is out of scope - it needs a destination stop the
commute model doesn't carry yet. Everything here is line/direction level,
which is correct for the common line-wide disruptions.
"""

from __future__ import annotations

from datetime import datetime, timedelta

from .models import Alert, Commute


def find_matched_commutes(alert: Alert, commutes, now: datetime) -> list[Commute]:
    """Return the commutes this alert affects, given the current time `now`
    (timezone-aware, in the system's local timezone). Order follows the input
    iterable; callers dedupe/rate-limit downstream."""
    return [c for c in commutes if is_affected(alert, c, now)]


def is_affected(alert: Alert, commute: Commute, now: datetime) -> bool:
    if not commute.is_enabled:
        return False
    if not _route_direction_matches(alert, commute):
        return False
    if now.isoweekday() not in commute.active_days:
        return False
    return _period_overlaps_window(alert, commute, now)


def _route_direction_matches(alert: Alert, commute: Commute) -> bool:
    for entity in alert.informed_entities:
        if entity.route_id != commute.route_id:
            continue
        # A direction-less entity affects the whole line (both directions).
        if entity.direction_id is None or entity.direction_id == commute.direction_id:
            return True
    return False


def commute_window(commute: Commute, now: datetime) -> tuple[datetime, datetime]:
    """The rider's travel window on `now`'s date: [leave-by, arrival]. leave-by
    is the arrival time minus the door-to-door travel estimate. If travel spans
    midnight, leave-by lands on the previous day."""
    arrival = now.replace(
        hour=commute.arrival_hour,
        minute=commute.arrival_minute,
        second=0,
        microsecond=0,
    )
    leave_by = arrival - timedelta(minutes=commute.total_travel_minutes)
    return leave_by, arrival


def _period_overlaps_window(alert: Alert, commute: Commute, now: datetime) -> bool:
    window_start, window_end = commute_window(commute, now)

    # No declared period => the alert is understood to be in effect right now.
    if not alert.active_periods:
        return True

    for period in alert.active_periods:
        start = period.start
        end = period.end
        # Open-ended start/end mean "unbounded on that side".
        if end is not None and end < window_start:
            continue
        if start is not None and start > window_end:
            continue
        return True
    return False
