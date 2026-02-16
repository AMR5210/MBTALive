from dataclasses import dataclass

import pytest

from app.providers import get_provider
from app.providers.template import TemplateProvider


@dataclass
class _FakeConfig:
    llm_provider: str
    gemini_api_key: str = ""
    gemini_model: str = "gemini-2.0-flash"
    bedrock_model_id: str = "anthropic.claude-3-5-sonnet-20241022-v2:0"
    aws_region: str = "us-east-1"


def test_template_is_selectable():
    assert isinstance(get_provider(_FakeConfig(llm_provider="template")), TemplateProvider)


def test_gemini_requires_api_key():
    with pytest.raises(ValueError, match="GEMINI_API_KEY"):
        get_provider(_FakeConfig(llm_provider="gemini", gemini_api_key=""))


def test_gemini_selectable_with_api_key():
    from app.providers.gemini import GeminiProvider

    provider = get_provider(_FakeConfig(llm_provider="gemini", gemini_api_key="test-key"))
    assert isinstance(provider, GeminiProvider)


def test_bedrock_selectable_without_gemini_key():
    from app.providers.bedrock import BedrockProvider

    provider = get_provider(_FakeConfig(llm_provider="bedrock"))
    assert isinstance(provider, BedrockProvider)


def test_unknown_provider_raises():
    with pytest.raises(ValueError, match="unknown LLM_PROVIDER"):
        get_provider(_FakeConfig(llm_provider="something-else"))
