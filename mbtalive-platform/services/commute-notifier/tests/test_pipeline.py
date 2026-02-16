import json
import unittest
from datetime import datetime
from zoneinfo import ZoneInfo

from app.models import Commute
from app.pipeline import notifications_for
from app.providers.template import TemplateProvider
from app.wire import parse_alert_envelope

# A Wednesday 08:45 in MBTA's timezone - the alert's active period below is in
# the same zone, so the commute window [08:05, 08:45] overlaps it.
NOW = datetime(2024, 1, 3, 8, 45, tzinfo=ZoneInfo("America/New_York"))

ALERT_ENVELOPE = {
    "event_type": "update",
    "route_id": "Green-E",
    "ingested_at": "2024-01-03T13:00:00Z",
    "resource": {
        "id": "alert-snow-1",
        "type": "alert",
        "attributes": {
            "header": "Heavy snow slowing Green Line E service",
            "description": "Expect residual delays.",
            "effect": "DELAY",
            "cause": "SNOW",
            "severity": 5,
            "informed_entity": [{"route": "Green-E", "direction_id": 0, "stop": "place-nuniv"}],
            "active_period": [
                {"start": "2024-01-03T07:00:00-05:00", "end": "2024-01-03T10:00:00-05:00"}
            ],
        },
    },
}


def commute(commute_id, user_id, route_id="Green-E", direction_id=0, active_days=frozenset({1, 2, 3, 4, 5})):
    return Commute(
        id=commute_id,
        user_id=user_id,
        route_id=route_id,
        route_name="Green Line E" if route_id.startswith("Green") else route_id,
        stop_id="place-nuniv",
        stop_name="Northeastern University",
        direction_id=direction_id,
        direction_name="Medford/Tufts",
        arrival_hour=8,
        arrival_minute=45,
        total_travel_minutes=40,
        notify_minutes_before=10,
        active_days=active_days,
        is_enabled=True,
    )


class PipelineTests(unittest.TestCase):
    def setUp(self):
        self.alert = parse_alert_envelope(json.dumps(ALERT_ENVELOPE).encode(), "Green-E")
        self.assertIsNotNone(self.alert)
        self.provider = TemplateProvider()

    def test_end_to_end_only_affected_rider_notified(self):
        commutes = [
            commute("hit", "u1"),                                  # matches
            commute("miss-line", "u2", route_id="Red"),            # wrong line
            commute("miss-dir", "u3", direction_id=1),             # wrong direction
            commute("miss-day", "u4", active_days=frozenset({6, 7})),  # not active Wed
        ]
        notes = notifications_for(self.alert, commutes, self.provider, NOW)

        self.assertEqual(len(notes), 1)
        note = notes[0]
        self.assertEqual(note["user_id"], "u1")
        self.assertEqual(note["route_id"], "Green-E")
        self.assertEqual(note["kind"], "commute_impact")
        # Synthesized text is grounded in the matched commute's facts.
        self.assertIn("Green Line E", note["text"])
        self.assertIn("Medford/Tufts", note["text"])
        self.assertIn("8:05 AM", note["text"])

    def test_no_commutes_no_notifications(self):
        self.assertEqual(notifications_for(self.alert, [], self.provider, NOW), [])

    def test_is_deterministic(self):
        commutes = [commute("hit", "u1")]
        first = notifications_for(self.alert, commutes, self.provider, NOW)
        second = notifications_for(self.alert, commutes, self.provider, NOW)
        self.assertEqual(first, second)


if __name__ == "__main__":
    unittest.main()
