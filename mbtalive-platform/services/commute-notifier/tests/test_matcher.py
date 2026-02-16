import unittest
from datetime import datetime, timedelta, timezone

from app.matcher import commute_window, find_matched_commutes, is_affected
from app.models import ActivePeriod, Alert, Commute, InformedEntity

# A Wednesday (isoweekday == 3), arrival at 08:45 local.
NOW = datetime(2024, 1, 3, 8, 45, tzinfo=timezone.utc)


def make_commute(
    *,
    commute_id="c1",
    route_id="Green-E",
    direction_id=0,
    active_days=frozenset({1, 2, 3, 4, 5}),
    enabled=True,
    arrival=(8, 45),
    travel=40,
):
    return Commute(
        id=commute_id,
        user_id="u1",
        route_id=route_id,
        route_name="Green Line E",
        stop_id="place-nuniv",
        stop_name="Northeastern University",
        direction_id=direction_id,
        direction_name="Medford/Tufts",
        arrival_hour=arrival[0],
        arrival_minute=arrival[1],
        total_travel_minutes=travel,
        notify_minutes_before=10,
        active_days=active_days,
        is_enabled=enabled,
    )


def make_alert(*, route="Green-E", direction=None, periods=()):
    return Alert(
        alert_id="a1",
        route_key=route,
        header="Snow slowing service",
        description="",
        effect="DELAY",
        cause="SNOW",
        severity=5,
        informed_entities=(InformedEntity(route_id=route, stop_id=None, direction_id=direction),),
        active_periods=tuple(periods),
        ingested_at=None,
    )


class MatcherTests(unittest.TestCase):
    def test_route_and_direction_match(self):
        self.assertTrue(is_affected(make_alert(route="Green-E", direction=0), make_commute(), NOW))

    def test_wrong_route_no_match(self):
        self.assertFalse(is_affected(make_alert(route="Red"), make_commute(route_id="Green-E"), NOW))

    def test_wrong_direction_no_match(self):
        self.assertFalse(is_affected(make_alert(direction=1), make_commute(direction_id=0), NOW))

    def test_directionless_entity_matches_both(self):
        self.assertTrue(is_affected(make_alert(direction=None), make_commute(direction_id=0), NOW))
        self.assertTrue(is_affected(make_alert(direction=None), make_commute(direction_id=1), NOW))

    def test_disabled_commute_never_matches(self):
        self.assertFalse(is_affected(make_alert(), make_commute(enabled=False), NOW))

    def test_inactive_day_no_match(self):
        # NOW is a Wednesday (3); weekend-only commute should not match.
        self.assertFalse(is_affected(make_alert(), make_commute(active_days=frozenset({6, 7})), NOW))

    def test_no_active_period_is_in_effect_now(self):
        self.assertTrue(is_affected(make_alert(periods=()), make_commute(), NOW))

    def test_period_overlapping_window_matches(self):
        period = ActivePeriod(
            start=NOW.replace(hour=7, minute=0),
            end=NOW.replace(hour=10, minute=0),
        )
        self.assertTrue(is_affected(make_alert(periods=[period]), make_commute(), NOW))

    def test_period_after_window_no_match(self):
        period = ActivePeriod(
            start=NOW.replace(hour=12, minute=0),
            end=NOW.replace(hour=13, minute=0),
        )
        self.assertFalse(is_affected(make_alert(periods=[period]), make_commute(), NOW))

    def test_period_before_window_no_match(self):
        period = ActivePeriod(
            start=NOW.replace(hour=4, minute=0),
            end=NOW.replace(hour=5, minute=0),
        )
        self.assertFalse(is_affected(make_alert(periods=[period]), make_commute(), NOW))

    def test_open_ended_period_matches(self):
        period = ActivePeriod(start=NOW.replace(hour=6, minute=0), end=None)
        self.assertTrue(is_affected(make_alert(periods=[period]), make_commute(), NOW))

    def test_commute_window_spans_travel_time(self):
        leave_by, arrival = commute_window(make_commute(arrival=(8, 45), travel=40), NOW)
        self.assertEqual(arrival, NOW.replace(hour=8, minute=45, second=0, microsecond=0))
        self.assertEqual(leave_by, arrival - timedelta(minutes=40))

    def test_find_matched_returns_only_affected(self):
        affected = make_commute(commute_id="hit", route_id="Green-E", direction_id=0)
        other_line = make_commute(commute_id="miss1", route_id="Red")
        other_dir = make_commute(commute_id="miss2", route_id="Green-E", direction_id=1)
        matches = find_matched_commutes(
            make_alert(route="Green-E", direction=0),
            [affected, other_line, other_dir],
            NOW,
        )
        self.assertEqual([c.id for c in matches], ["hit"])


if __name__ == "__main__":
    unittest.main()
