from app.providers.template import TemplateProvider


def test_summarize_alert_includes_header_and_effect():
    provider = TemplateProvider()
    text = provider.summarize_alert(
        header="Shuttle buses replace Red Line service",
        description="Due to a signal problem...",
        effect="SHUTTLE",
        cause="SIGNAL_PROBLEM",
    )
    assert "Shuttle buses replace Red Line service" in text
    assert "signal problem" in text.lower()


def test_summarize_alert_omits_unknown_cause():
    provider = TemplateProvider()
    text = provider.summarize_alert(
        header="Minor delays",
        description="",
        effect="DELAY",
        cause="UNKNOWN_CAUSE",
    )
    assert "unknown cause" not in text.lower()


def test_explain_delay_pattern_reports_direction_and_minutes():
    provider = TemplateProvider()
    text = provider.explain_delay_pattern(
        route_id="Orange",
        direction_id=1,
        event_count=4,
        avg_delay_seconds=480,
        worst_severity="major",
    )
    assert "Orange" in text
    assert "inbound" in text
    assert "8.0 min" in text
