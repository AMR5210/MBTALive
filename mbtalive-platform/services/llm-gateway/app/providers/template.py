"""Deterministic, no-network implementation of LLMProvider.

A real, complete provider (not a test mock) used as the default so the service
runs end-to-end (Kafka in, Kafka out) with zero cloud credentials - useful for
local/kind development and to show the provider boundary is genuinely
swappable: BedrockProvider and TemplateProvider satisfy the same interface.
"""

from .base import LLMProvider


class TemplateProvider(LLMProvider):
    def summarize_alert(
        self, header: str, description: str, effect: str, cause: str
    ) -> str:
        cause_clause = (
            f" due to {cause.replace('_', ' ').lower()}"
            if cause and cause != "UNKNOWN_CAUSE"
            else ""
        )
        return f"{effect.replace('_', ' ').capitalize()}{cause_clause}: {header}"

    def explain_delay_pattern(
        self,
        route_id: str,
        direction_id: int,
        event_count: int,
        avg_delay_seconds: float,
        worst_severity: str,
    ) -> str:
        avg_minutes = round(avg_delay_seconds / 60, 1)
        direction = "outbound" if direction_id == 0 else "inbound"
        return (
            f"Heads up: {route_id} Line {direction} trains have been running "
            f"~{avg_minutes} min behind schedule across {event_count} recent "
            f"arrivals ({worst_severity} severity). Expect continued delays."
        )
