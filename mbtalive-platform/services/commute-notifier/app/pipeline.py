"""The match -> enrich -> synthesize chain as pure functions, with no Kafka or
metrics. main.py's alert loop calls these (adding dedup, metrics, and the
Kafka publish around them); tests call them directly to exercise the whole
logic end-to-end deterministically with the TemplateProvider.
"""

from __future__ import annotations

from datetime import datetime

from .enrich import build_bundle
from .matcher import find_matched_commutes
from .models import Alert, Commute
from .providers.base import LLMProvider


def synthesize_for(provider: LLMProvider, alert: Alert, commute: Commute, now: datetime) -> str:
    """Build the grounded bundle for one matched commute and phrase it."""
    return provider.personalize_alert(build_bundle(alert, commute, now))


def notifications_for(alert: Alert, commutes, provider: LLMProvider, now: datetime) -> list[dict]:
    """Every personalized notification an alert produces against the given
    commutes - matched, enriched, and synthesized. The shape mirrors what
    main.py publishes to mbta-notifications (minus generated_at)."""
    result = []
    for commute in find_matched_commutes(alert, commutes, now):
        result.append(
            {
                "user_id": commute.user_id,
                "route_id": commute.route_id,
                "kind": "commute_impact",
                "text": synthesize_for(provider, alert, commute, now),
            }
        )
    return result
