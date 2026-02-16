"""Turns a matched (alert, commute) pair into the grounded context bundle the
LLM is asked to phrase. Pure and stdlib-only so it unit-tests without Kafka or
boto3.

The bundle is a flat dict of already-decided facts: the LLM's job is to phrase
and prioritize, never to compute or invent. `baseline` and `live`
are optional enrichment slots - populated later by a Postgres history query and
an on-demand predictions fetch - and are simply omitted from the bundle when
absent rather than faked.
"""

from __future__ import annotations

from datetime import datetime

from .matcher import commute_window
from .models import Alert, Commute


def _fmt_clock(when: datetime) -> str:
    # 8:05 AM style, no leading zero on the hour, matching the app's wording.
    hour12 = when.hour % 12 or 12
    meridiem = "AM" if when.hour < 12 else "PM"
    return f"{hour12}:{when.minute:02d} {meridiem}"


def build_bundle(
    alert: Alert,
    commute: Commute,
    now: datetime,
    baseline: dict | None = None,
    live: dict | None = None,
) -> dict:
    """Assemble the flat, grounded fact bundle handed to the provider. Every
    value here is either a known fact from the alert/commute or a
    deterministically derived one (leave-by) - nothing the model must reason
    numerically about."""
    leave_by, arrival = commute_window(commute, now)

    bundle: dict = {
        "line": commute.route_name or commute.route_id,
        "direction": commute.direction_name,
        "stop": commute.stop_name,
        "effect": alert.effect,
        "cause": alert.cause,
        "severity": alert.severity,
        "headline": alert.header,
        "usual_arrival": _fmt_clock(arrival),
        "usual_leave_by": _fmt_clock(leave_by),
    }

    # Optional enrichment - included only when we actually have it, so the
    # prompt never carries a null the model might narrate as a fact.
    if baseline:
        bundle["baseline"] = baseline
    if live:
        bundle["live"] = live

    return bundle
