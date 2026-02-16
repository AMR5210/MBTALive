import json

from app.wire import parse_alert_envelope, parse_delay_event


def test_parse_alert_envelope_extracts_fields():
    raw = json.dumps(
        {
            "event_type": "update",
            "resource": {
                "attributes": {
                    "header": "Shuttle buses replace Red Line service",
                    "description": "Signal problem",
                    "effect": "SHUTTLE",
                    "cause": "SIGNAL_PROBLEM",
                }
            },
        }
    ).encode()
    parsed = parse_alert_envelope(raw)
    assert parsed["header"] == "Shuttle buses replace Red Line service"
    assert parsed["effect"] == "SHUTTLE"


def test_parse_alert_envelope_ignores_remove_events():
    raw = json.dumps({"event_type": "remove", "removed": {"id": "1"}}).encode()
    assert parse_alert_envelope(raw) is None


def test_parse_alert_envelope_ignores_missing_header():
    raw = json.dumps({"event_type": "add", "resource": {"attributes": {}}}).encode()
    assert parse_alert_envelope(raw) is None


def test_parse_alert_envelope_ignores_malformed_json():
    assert parse_alert_envelope(b"{not valid") is None


def test_parse_delay_event_extracts_full_record():
    raw = json.dumps(
        {
            "route_id": "Red",
            "trip_id": "trip1",
            "stop_id": "stop1",
            "direction_id": 0,
            "delay_seconds": 300,
            "severity": "minor",
            "detected_at": "2026-07-24T08:00:00Z",
        }
    ).encode()
    parsed = parse_delay_event(raw)
    assert parsed["route_id"] == "Red"
    assert parsed["delay_seconds"] == 300


def test_parse_delay_event_rejects_incomplete_record():
    raw = json.dumps({"route_id": "Red"}).encode()
    assert parse_delay_event(raw) is None
