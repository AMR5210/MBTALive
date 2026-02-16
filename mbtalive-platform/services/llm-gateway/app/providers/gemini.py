"""Google AI Studio's Gemini API implementation of LLMProvider - the default:
it has a genuine free tier (an API key from aistudio.google.com, no billing
account required) with rate limits that comfortably cover this service's
traffic: alert summarization only fires when MBTA publishes an alert, and the
delay-pattern path is throttled by PatternTracker's cooldown, so real call
volume stays well under any free-tier per-minute cap.

Plain REST via `requests`, not the official google-generativeai SDK - keeps
the container lean, same reasoning as using kafka-go over confluent-kafka-go
for the ingestion service. More cloud-agnostic than Bedrock in one respect:
this is a public HTTPS endpoint reachable with just an API key, not tied to
running on GCP infrastructure.
"""

import logging

import requests

from .base import LLMProvider
from .prompts import ALERT_SUMMARY_PROMPT, DELAY_PATTERN_PROMPT

logger = logging.getLogger(__name__)


class GeminiProvider(LLMProvider):
    def __init__(self, api_key: str, model: str, max_output_tokens: int = 200, timeout_seconds: int = 15):
        self._api_key = api_key
        self._model = model
        self._max_output_tokens = max_output_tokens
        self._timeout_seconds = timeout_seconds

    def _invoke(self, prompt: str) -> str:
        url = f"https://generativelanguage.googleapis.com/v1beta/models/{self._model}:generateContent"
        body = {
            "contents": [{"parts": [{"text": prompt}]}],
            "generationConfig": {"maxOutputTokens": self._max_output_tokens},
        }
        response = requests.post(
            url,
            params={"key": self._api_key},
            json=body,
            timeout=self._timeout_seconds,
        )
        response.raise_for_status()
        payload = response.json()
        try:
            return payload["candidates"][0]["content"]["parts"][0]["text"].strip()
        except (KeyError, IndexError) as exc:
            logger.error("unexpected Gemini response shape: %s", payload)
            raise RuntimeError("unexpected Gemini response shape") from exc

    def summarize_alert(self, header: str, description: str, effect: str, cause: str) -> str:
        prompt = ALERT_SUMMARY_PROMPT.format(
            header=header, description=description or "", effect=effect, cause=cause
        )
        return self._invoke(prompt)

    def explain_delay_pattern(
        self,
        route_id: str,
        direction_id: int,
        event_count: int,
        avg_delay_seconds: float,
        worst_severity: str,
    ) -> str:
        prompt = DELAY_PATTERN_PROMPT.format(
            route_id=route_id,
            direction_id=direction_id,
            event_count=event_count,
            avg_minutes=round(avg_delay_seconds / 60, 1),
            worst_severity=worst_severity,
        )
        return self._invoke(prompt)
