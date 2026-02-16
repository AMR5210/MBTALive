"""Provider-agnostic LLM interface for commute-notifier.

Same seam as llm-gateway's providers/base.py, but a different method: this
service's LLM job is to turn a grounded (alert + commute) fact bundle into one
personalized, actionable rider heads-up. Every caller depends on LLMProvider,
never on boto3 or a Bedrock model id directly, so swapping to Gemini/Vertex/a
self-hosted model is one new class here and nothing in main.py.
"""

from abc import ABC, abstractmethod


class LLMProvider(ABC):
    @abstractmethod
    def personalize_alert(self, bundle: dict) -> str:
        """Turn a grounded (alert + commute) fact bundle into ONE short,
        plain-English, actionable notification for that specific rider.
        Implementations must not introduce facts absent from the bundle."""
