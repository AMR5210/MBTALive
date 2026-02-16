"""Bedrock isn't the active default provider, but it's real, complete code
kept as proof the LLMProvider interface genuinely swaps across providers -
that claim is only worth anything if this code is actually verified, not
just written and left untested because nothing currently calls it in
production. Mocks the boto3 client so this runs with zero AWS credentials
or network access, same as every other test in this suite.

Uses Bedrock's provider-agnostic Converse API (works across Amazon Nova,
Anthropic Claude, Meta Llama, etc.), so these mocks assert the Converse
request/response shape rather than any single provider's native format.
"""

from unittest.mock import MagicMock, patch

from app.providers.bedrock import BedrockProvider


def _fake_bedrock_response(text: str):
    return {"output": {"message": {"content": [{"text": text}]}}}


@patch("app.providers.bedrock.boto3.client")
def test_summarize_alert_sends_converse_shape_and_parses_response(mock_boto_client):
    mock_client = MagicMock()
    mock_client.converse.return_value = _fake_bedrock_response("Shuttle buses on the Red Line due to a signal problem.")
    mock_boto_client.return_value = mock_client

    provider = BedrockProvider(model_id="us.amazon.nova-lite-v1:0", region="us-east-1")
    result = provider.summarize_alert(
        header="Shuttle buses replace Red Line service",
        description="Signal problem",
        effect="SHUTTLE",
        cause="SIGNAL_PROBLEM",
    )

    assert result == "Shuttle buses on the Red Line due to a signal problem."

    call_kwargs = mock_client.converse.call_args.kwargs
    assert call_kwargs["modelId"] == "us.amazon.nova-lite-v1:0"
    sent = call_kwargs["messages"][0]
    assert sent["role"] == "user"
    assert "Shuttle buses replace Red Line service" in sent["content"][0]["text"]


@patch("app.providers.bedrock.boto3.client")
def test_explain_delay_pattern_parses_response(mock_boto_client):
    mock_client = MagicMock()
    mock_client.converse.return_value = _fake_bedrock_response("Orange Line delays expected for 20 more minutes.")
    mock_boto_client.return_value = mock_client

    provider = BedrockProvider(model_id="us.amazon.nova-lite-v1:0", region="us-east-1")
    result = provider.explain_delay_pattern(
        route_id="Orange", direction_id=1, event_count=4, avg_delay_seconds=480, worst_severity="major"
    )

    assert result == "Orange Line delays expected for 20 more minutes."
    call_kwargs = mock_client.converse.call_args.kwargs
    assert "Orange" in call_kwargs["messages"][0]["content"][0]["text"]


@patch("app.providers.bedrock.boto3.client")
def test_unexpected_response_shape_raises(mock_boto_client):
    mock_client = MagicMock()
    mock_client.converse.return_value = {"unexpected": "shape"}
    mock_boto_client.return_value = mock_client

    provider = BedrockProvider(model_id="us.amazon.nova-lite-v1:0", region="us-east-1")
    try:
        provider.summarize_alert(header="x", description="", effect="DELAY", cause="UNKNOWN_CAUSE")
        assert False, "expected RuntimeError"
    except RuntimeError:
        pass
