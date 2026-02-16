import unittest

from app.commute_cache import CommuteCache
from app.models import Commute


def make_commute(commute_id="c1", route_id="Green-E"):
    return Commute(
        id=commute_id,
        user_id="u1",
        route_id=route_id,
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


class CommuteCacheTests(unittest.TestCase):
    def test_upsert_and_snapshot(self):
        cache = CommuteCache()
        cache.upsert(make_commute("c1"))
        cache.upsert(make_commute("c2"))
        self.assertEqual(len(cache), 2)
        self.assertEqual({c.id for c in cache.snapshot()}, {"c1", "c2"})

    def test_upsert_replaces_same_id(self):
        cache = CommuteCache()
        cache.upsert(make_commute("c1", route_id="Green-E"))
        cache.upsert(make_commute("c1", route_id="Red"))
        self.assertEqual(len(cache), 1)
        self.assertEqual(cache.snapshot()[0].route_id, "Red")

    def test_delete(self):
        cache = CommuteCache()
        cache.upsert(make_commute("c1"))
        cache.delete("c1")
        self.assertEqual(len(cache), 0)

    def test_delete_missing_is_noop(self):
        cache = CommuteCache()
        cache.delete("nope")  # must not raise
        self.assertEqual(len(cache), 0)

    def test_snapshot_is_a_copy(self):
        cache = CommuteCache()
        cache.upsert(make_commute("c1"))
        snap = cache.snapshot()
        cache.upsert(make_commute("c2"))
        self.assertEqual(len(snap), 1)  # snapshot unaffected by later writes


if __name__ == "__main__":
    unittest.main()
