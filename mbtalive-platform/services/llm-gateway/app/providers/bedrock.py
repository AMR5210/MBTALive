"""Amazon Bedrock implementation of LLMProvider.

Uses Bedrock's Converse API, which is provider-agnostic - the same
request/response shape works across Amazon Nova, Anthropic Claude, Meta Llama,
Mistral, etc. - so the model is swappable via BEDROCK_MODEL_ID without touching
this code. Defaults to an Amazon Nova model (see app/config.py): Nova is
AWS-native and billed as ordinary AWS usage rather than through AWS Marketplace,
which sidesteps the Marketplace subscription/payment gate that blocks Anthropic
models on some accounts.
"""

import logging

import boto3

from .base import LLMProvider
from .prompts import ALERT_SUMMARY_PROMPT, DELAY_PATTERN_PROMPT

logger = logging.getLogger(__name__)


class BedrockProvider(LLMProvider):
    def __init__(self, model_id: str, region: str, max_tokens: int = 200):
        self._client = boto3.client("bedrock-runtime", region_name=region)
        self._model_id = model_id
        self._max_tokens = max_tokens

    def _invoke(self, prompt: str) -> str:
        response = self._client.converse(
            modelId=self._model_id,
            messages=[{"role": "user", "content": [{"text": prompt}]}],
            inferenceConfig={"maxTokens": self._max_tokens},
        )
        try:
            return response["output"]["message"]["content"][0]["text"].strip()
        except (KeyError, IndexError) as exc:
            logger.error("unexpected Bedrock response shape: %s", response)
            raise RuntimeError("unexpected Bedrock response shape") from exc

    def summarize_alert(
        self, header: str, description: str, effect: str, cause: str
    ) -> str:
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
