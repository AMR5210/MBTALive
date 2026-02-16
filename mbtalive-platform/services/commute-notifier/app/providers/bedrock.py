"""Amazon Bedrock implementation of LLMProvider.

Uses Bedrock's provider-agnostic Converse API, identical to llm-gateway's
BedrockProvider so the two services share operational behavior (model id via
env, IRSA-based auth). Defaults to an Amazon Nova model (see
app/config.py): Nova is AWS-native and billed as ordinary AWS usage rather than
through AWS Marketplace, sidestepping the Marketplace subscription/payment gate
that blocks Anthropic models on some accounts. Nova Lite is cheap enough for
these short, high-volume summaries.
"""

import logging

import boto3

from .base import LLMProvider
from .prompts import COMMUTE_ALERT_PROMPT, render_facts

logger = logging.getLogger(__name__)


class BedrockProvider(LLMProvider):
    def __init__(self, model_id: str, region: str, max_tokens: int = 120):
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

    def personalize_alert(self, bundle: dict) -> str:
        prompt = COMMUTE_ALERT_PROMPT.format(facts=render_facts(bundle))
        return self._invoke(prompt)
