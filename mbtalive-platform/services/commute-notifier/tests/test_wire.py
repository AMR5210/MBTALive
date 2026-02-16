import json
import unittest

from app.wire import parse_alert_envelope, parse_commute_message

ALERT_ENVELOPE = {
    "event_type": "update",
    "route_id": "Green-E",
    "ingested_at": "2024-01-03T08:00:00Z",
    "resource": {
        "id": "alert-123",
        "type": "alert",
        "attributes": {
            "header": "Snow slowing Green Line E service",
            "description": "Heavy snow is causing delays.",
            "effect": "DELAY",
            "cause": "SNOW",
            "severity": 5,
            "informed_entity": [
                {
                    "route": "Green-E",
                    "route_type": 0,
                    "direction_id": 0,
                    "stop": "place-nuniv",
                    "activities": ["BOARD", "RIDE"],
                }
            ],
            "active_period": [
                {"start": "2024-01-03T07:00:00-05:00", "end": "2024-01-03T10:00:00-05:00"}
            ],
        },
    },
}

COMMUTE = {
    "id": "c1",
    "user_id": "u1",
    "route_id": "Green-E",
    "route_name": "Green Line E",
    "stop_id": "place-nuniv",
    "stop_name": "Northeastern University",
    "direction_id": 0,
    "direction_name": "Medford/Tufts",
    "arrival_hour": 8,
    "arrival_minute": 45,
    "total_travel_minutes": 40,
    "notify_minutes_before": 10,
    "active_days": [1, 2, 3, 4, 5],
    "is_enabled": True,
}


class AlertParsingTests(unittest.TestCase):
    def test_extracts_informed_entity_and_period(self):
        alert = parse_alert_envelope(json.dumps(ALERT_ENVELOPE).encode(), "Green-E")
        self.assertIsNotNone(alert)
        self.assertEqual(alert.effect, "DELAY")
        self.assertEqual(alert.cause, "SNOW")
        self.assertEqual(alert.severity, 5)
        self.assertEqual(alert.alert_id, "alert-123")
        self.assertEqual(len(alert.informed_entities), 1)
        entity = alert.informed_entities[0]
        self.assertEqual(entity.route_id, "Green-E")
        self.assertEqual(entity.direction_id, 0)
        self.assertEqual(entity.stop_id, "place-nuniv")
        self.assertEqual(len(alert.active_periods), 1)
        self.assertIsNotNone(alert.active_periods[0].start)
        self.assertIsNotNone(alert.active_periods[0].end)
        self.assertEqual(alert.ingested_at, "2024-01-03T08:00:00Z")

    def test_remove_event_is_ignored(self):
        env = dict(ALERT_ENVELOPE, event_type="remove")
        self.assertIsNone(parse_alert_envelope(json.dumps(env).encode()))

    def test_missing_header_is_ignored(self):
        env = json.loads(json.dumps(ALERT_ENVELOPE))
        env["resource"]["attributes"].pop("header")
        self.assertIsNone(parse_alert_envelope(json.dumps(env).encode()))

    def test_malformed_json_returns_none(self):
        self.assertIsNone(parse_alert_envelope(b"not json"))

    def test_directionless_entity_parses_as_none(self):
        env = json.loads(json.dumps(ALERT_ENVELOPE))
        env["resource"]["attributes"]["informed_entity"][0].pop("direction_id")
        alert = parse_alert_envelope(json.dumps(env).encode())
        self.assertIsNone(alert.informed_entities[0].direction_id)


class CommuteParsingTests(unittest.TestCase):
    def test_upsert(self):
        value = json.dumps({"event_type": "upsert", "commute": COMMUTE}).encode()
        parsed = parse_commute_message(b"c1", value)
        self.assertIsNotNone(parsed)
        commute_id, commute = parsed
        self.assertEqual(commute_id, "c1")
        self.assertIsNotNone(commute)
        self.assertEqual(commute.route_id, "Green-E")
        self.assertEqual(commute.direction_id, 0)
        self.assertEqual(commute.active_days, frozenset({1, 2, 3, 4, 5}))
        self.assertTrue(commute.is_enabled)

    def test_tombstone_is_delete(self):
        commute_id, commute = parse_commute_message(b"c1", None)
        self.assertEqual(commute_id, "c1")
        self.assertIsNone(commute)

    def test_explicit_delete_envelope(self):
        value = json.dumps({"event_type": "delete"}).encode()
        commute_id, commute = parse_commute_message(b"c1", value)
        self.assertEqual(commute_id, "c1")
        self.assertIsNone(commute)

    def test_malformed_value_returns_none(self):
        self.assertIsNone(parse_commute_message(b"c1", b"not json"))

    def test_missing_key_returns_none(self):
        self.assertIsNone(parse_commute_message(None, b"{}"))


if __name__ == "__main__":
    unittest.main()
