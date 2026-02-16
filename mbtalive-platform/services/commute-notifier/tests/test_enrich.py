import unittest
from datetime import datetime, timezone

from app.enrich import build_bundle
from app.models import Alert, Commute, InformedEntity

NOW = datetime(2024, 1, 3, 8, 45, tzinfo=timezone.utc)


def make_alert():
    return Alert(
        alert_id="a1",
        route_key="Green-E",
        header="Snow slowing service",
        description="",
        effect="DELAY",
        cause="SNOW",
        severity=5,
        informed_entities=(InformedEntity("Green-E", None, 0),),
        active_periods=(),
        ingested_at=None,
    )


def make_commute():
    return Commute(
        id="c1",
        user_id="u1",
        route_id="Green-E",
        route_name="Green Line E",
        stop_id="place-nuniv",
        stop_name="Northeastern University",
        direction_id=0,
        direction_name="Medford/Tufts",
        arrival_hour=8,
        arrival_minute=45,
        total_travel_minutes=40,
        notify_minutes_before=10,
        active_days=frozenset({1, 2, 3, 4, 5}),
        is_enabled=True,
    )


class EnrichTests(unittest.TestCase):
    def test_bundle_core_fields(self):
        bundle = build_bundle(make_alert(), make_commute(), NOW)
        self.assertEqual(bundle["line"], "Green Line E")
        self.assertEqual(bundle["direction"], "Medford/Tufts")
        self.assertEqual(bundle["stop"], "Northeastern University")
        self.assertEqual(bundle["effect"], "DELAY")
        self.assertEqual(bundle["usual_arrival"], "8:45 AM")
        self.assertEqual(bundle["usual_leave_by"], "8:05 AM")

    def test_baseline_and_live_omitted_when_absent(self):
        bundle = build_bundle(make_alert(), make_commute(), NOW)
        self.assertNotIn("baseline", bundle)
        self.assertNotIn("live", bundle)

    def test_baseline_included_when_present(self):
        bundle = build_bundle(
            make_alert(),
            make_commute(),
            NOW,
            baseline={"typical_delay_min": 3, "observed_extra_min": 10},
        )
        self.assertEqual(bundle["baseline"]["observed_extra_min"], 10)


if __name__ == "__main__":
    unittest.main()
