from app.pattern_tracker import DelayObservation, PatternTracker


def obs(route="Red", direction=0, delay=300, severity="minor", t=0.0):
    return DelayObservation(
        route_id=route, direction_id=direction, delay_seconds=delay, severity=severity, detected_at=t
    )


def test_below_threshold_produces_no_alert():
    tracker = PatternTracker(window_seconds=900, min_events=3, cooldown_seconds=600)
    assert tracker.observe(obs(t=0)) is None
    assert tracker.observe(obs(t=10)) is None


def test_threshold_crossing_produces_alert():
    tracker = PatternTracker(window_seconds=900, min_events=3, cooldown_seconds=600)
    tracker.observe(obs(t=0))
    tracker.observe(obs(t=10))
    alert = tracker.observe(obs(t=20))
    assert alert is not None
    assert alert.route_id == "Red"
    assert alert.event_count == 3


def test_different_directions_do_not_combine():
    tracker = PatternTracker(window_seconds=900, min_events=3, cooldown_seconds=600)
    tracker.observe(obs(direction=0, t=0))
    tracker.observe(obs(direction=1, t=10))
    alert = tracker.observe(obs(direction=0, t=20))
    assert alert is None  # only 2 events in direction 0's window


def test_different_routes_do_not_combine():
    tracker = PatternTracker(window_seconds=900, min_events=3, cooldown_seconds=600)
    tracker.observe(obs(route="Red", t=0))
    tracker.observe(obs(route="Orange", t=10))
    alert = tracker.observe(obs(route="Red", t=20))
    assert alert is None


def test_events_outside_window_are_pruned():
    tracker = PatternTracker(window_seconds=100, min_events=3, cooldown_seconds=600)
    tracker.observe(obs(t=0))
    tracker.observe(obs(t=10))
    # This event is 200s after the first two, well outside the 100s window -
    # the first two should have been pruned, leaving only 2 events total.
    alert = tracker.observe(obs(t=220))
    assert alert is None


def test_cooldown_suppresses_repeat_alert():
    tracker = PatternTracker(window_seconds=900, min_events=3, cooldown_seconds=600)
    tracker.observe(obs(t=0))
    tracker.observe(obs(t=10))
    first_alert = tracker.observe(obs(t=20))
    assert first_alert is not None

    # A 4th event 30s later is still within the 600s cooldown - no new alert.
    second_alert = tracker.observe(obs(t=50))
    assert second_alert is None


def test_alert_fires_again_after_cooldown_expires():
    tracker = PatternTracker(window_seconds=900, min_events=3, cooldown_seconds=100)
    tracker.observe(obs(t=0))
    tracker.observe(obs(t=10))
    first_alert = tracker.observe(obs(t=20))
    assert first_alert is not None

    later_alert = tracker.observe(obs(t=200))
    assert later_alert is not None


def test_worst_severity_is_reported():
    tracker = PatternTracker(window_seconds=900, min_events=3, cooldown_seconds=600)
    tracker.observe(obs(severity="minor", t=0))
    tracker.observe(obs(severity="major", t=10))
    alert = tracker.observe(obs(severity="minor", t=20))
    assert alert.worst_severity == "major"


def test_avg_delay_seconds_is_computed():
    tracker = PatternTracker(window_seconds=900, min_events=3, cooldown_seconds=600)
    tracker.observe(obs(delay=200, t=0))
    tracker.observe(obs(delay=300, t=10))
    alert = tracker.observe(obs(delay=400, t=20))
    assert alert.avg_delay_seconds == 300
