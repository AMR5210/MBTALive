"""Deterministic, no-network implementation of LLMProvider.

A real, complete provider (not a test mock), used as the code-level default so
the service runs end-to-end (Kafka in, Kafka out) with zero cloud credentials.
It also makes the whole pipeline deterministically testable: swap
LLM_PROVIDER=template and an injected alert produces a byte-stable
notification, so integration tests assert plumbing without LLM variance.
"""

from .base import LLMProvider


class TemplateProvider(LLMProvider):
    def personalize_alert(self, bundle: dict) -> str:
        effect = bundle["effect"].replace("_", " ").lower()
        line = bundle["line"]
        direction = bundle["direction"]
        leave_by = bundle["usual_leave_by"]

        sentence = (
            f"Heads up: {effect} on {line} toward {direction} around your commute."
        )

        baseline = bundle.get("baseline")
        if baseline and baseline.get("observed_extra_min"):
            sentence += f" Expect about {baseline['observed_extra_min']} extra min."

        sentence += f" Plan to leave by {leave_by}."
        return sentence
