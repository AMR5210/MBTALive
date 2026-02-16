"""Provider-agnostic LLM interface.

Bedrock is AWS-proprietary, so it can't be made portable the way
Kafka/Postgres/MinIO are; what stays portable is the boundary around it. Every
caller in this service depends on LLMProvider, never on boto3 or a Bedrock
model ID directly - swapping to Vertex AI, Azure OpenAI, or a self-hosted
vLLM/Ollama model behind an OpenAI-compatible endpoint means writing one new
class here, not touching alert_summarizer.py or delay_explainer.py.
"""

from abc import ABC, abstractmethod


class LLMProvider(ABC):
    @abstractmethod
    def summarize_alert(
        self, header: str, description: str, effect: str, cause: str
    ) -> str:
        """Turn MBTA's bureaucratic alert text into one plain-English sentence."""

    @abstractmethod
    def explain_delay_pattern(
        self,
        route_id: str,
        direction_id: int,
        event_count: int,
        avg_delay_seconds: float,
        worst_severity: str,
    ) -> str:
        """Turn a cluster of delay-events into a human-readable rider heads-up."""
