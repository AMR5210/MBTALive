from unittest.mock import MagicMock, patch

from app.providers.gemini import GeminiProvider


def _fake_gemini_response(text: str):
    mock_response = MagicMock()
    mock_response.raise_for_status = MagicMock()
    mock_response.json.return_value = {"candidates": [{"content": {"parts": [{"text": text}]}}]}
    return mock_response


@patch("app.providers.gemini.requests.post")
def test_summarize_alert_sends_gemini_shape_and_parses_response(mock_post):
    mock_post.return_value = _fake_gemini_response("Shuttle buses on the Red Line due to a signal problem.")

    provider = GeminiProvider(api_key="test-key", model="gemini-2.0-flash")
    result = provider.summarize_alert(
        header="Shuttle buses replace Red Line service",
        description="Signal problem",
        effect="SHUTTLE",
        cause="SIGNAL_PROBLEM",
    )

    assert result == "Shuttle buses on the Red Line due to a signal problem."

    call_args = mock_post.call_args
    assert "gemini-2.0-flash" in call_args.args[0]
    assert call_args.kwargs["params"] == {"key": "test-key"}
    sent_body = call_args.kwargs["json"]
    prompt_text = sent_body["contents"][0]["parts"][0]["text"]
    assert "Shuttle buses replace Red Line service" in prompt_text


@patch("app.providers.gemini.requests.post")
def test_explain_delay_pattern_parses_response(mock_post):
    mock_post.return_value = _fake_gemini_response("Orange Line delays expected for 20 more minutes.")

    provider = GeminiProvider(api_key="test-key", model="gemini-2.0-flash")
    result = provider.explain_delay_pattern(
        route_id="Orange", direction_id=1, event_count=4, avg_delay_seconds=480, worst_severity="major"
    )

    assert result == "Orange Line delays expected for 20 more minutes."
    sent_body = mock_post.call_args.kwargs["json"]
    assert "Orange" in sent_body["contents"][0]["parts"][0]["text"]


@patch("app.providers.gemini.requests.post")
def test_unexpected_response_shape_raises(mock_post):
    mock_response = MagicMock()
    mock_response.raise_for_status = MagicMock()
    mock_response.json.return_value = {"unexpected": "shape"}
    mock_post.return_value = mock_response

    provider = GeminiProvider(api_key="test-key", model="gemini-2.0-flash")
    try:
        provider.summarize_alert(header="x", description="", effect="DELAY", cause="UNKNOWN_CAUSE")
        assert False, "expected RuntimeError"
    except RuntimeError:
        pass


@patch("app.providers.gemini.requests.post")
def test_http_error_propagates(mock_post):
    import requests

    mock_response = MagicMock()
    mock_response.raise_for_status.side_effect = requests.HTTPError("429 rate limited")
    mock_post.return_value = mock_response

    provider = GeminiProvider(api_key="test-key", model="gemini-2.0-flash")
    try:
        provider.summarize_alert(header="x", description="", effect="DELAY", cause="UNKNOWN_CAUSE")
        assert False, "expected HTTPError to propagate"
    except requests.HTTPError:
        pass
