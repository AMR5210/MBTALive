from .base import LLMProvider
from .template import TemplateProvider


def get_provider(config) -> LLMProvider:
    """Provider selection lives in exactly one place - swapping providers never
    touches main.py or the matcher/enrich logic.

    "bedrock" is the production provider (see k8s/deployment.yaml),
    IRSA-bound to a least-privilege InvokeModel role. "template" is the
    zero-dependency, zero-network fallback and the code-level default, so the
    service can never fail to start for lack of credentials - and so the whole
    pipeline is deterministically testable. A Gemini provider can be added as
    one class here, exactly like llm-gateway's, without touching callers.
    """
    if config.llm_provider == "bedrock":
        from .bedrock import BedrockProvider

        return BedrockProvider(model_id=config.bedrock_model_id, region=config.aws_region)
    if config.llm_provider == "template":
        return TemplateProvider()
    raise ValueError(f"unknown LLM_PROVIDER: {config.llm_provider!r}")
