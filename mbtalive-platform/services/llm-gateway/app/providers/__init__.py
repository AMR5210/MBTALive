from .base import LLMProvider
from .template import TemplateProvider


def get_provider(config) -> LLMProvider:
    """Provider selection lives in exactly one place - swapping providers
    never touches main.py, pattern_tracker.py, or wire.py.

    "gemini" is the default (see k8s/deployment.yaml): Google AI
    Studio's free tier needs only an API key, no billing account, and its
    rate limit comfortably covers this service's real traffic. "bedrock" is
    a complete, tested alternative that swaps across cloud providers without
    the IAM/IRSA setup or per-token cost unless you enable it. "template" is
    the zero-dependency, zero-network fallback so the service can never fail
    to start for lack of an API key or credentials."""
    if config.llm_provider == "gemini":
        from .gemini import GeminiProvider

        if not config.gemini_api_key:
            raise ValueError("LLM_PROVIDER=gemini requires GEMINI_API_KEY to be set")
        return GeminiProvider(api_key=config.gemini_api_key, model=config.gemini_model)
    if config.llm_provider == "bedrock":
        from .bedrock import BedrockProvider

        return BedrockProvider(model_id=config.bedrock_model_id, region=config.aws_region)
    if config.llm_provider == "template":
        return TemplateProvider()
    raise ValueError(f"unknown LLM_PROVIDER: {config.llm_provider!r}")
