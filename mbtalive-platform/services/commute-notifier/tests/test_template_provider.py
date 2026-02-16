import unittest

from app.providers.template import TemplateProvider

BUNDLE = {
    "line": "Green Line E",
    "direction": "Medford/Tufts",
    "stop": "Northeastern University",
    "effect": "DELAY",
    "cause": "SNOW",
    "severity": 5,
    "headline": "Snow slowing service",
    "usual_arrival": "8:45 AM",
    "usual_leave_by": "8:05 AM",
}


class TemplateProviderTests(unittest.TestCase):
    def setUp(self):
        self.provider = TemplateProvider()

    def test_mentions_line_direction_and_leave_by(self):
        text = self.provider.personalize_alert(BUNDLE)
        self.assertIn("Green Line E", text)
        self.assertIn("Medford/Tufts", text)
        self.assertIn("8:05 AM", text)

    def test_is_deterministic(self):
        self.assertEqual(
            self.provider.personalize_alert(BUNDLE),
            self.provider.personalize_alert(BUNDLE),
        )

    def test_only_uses_bundle_facts(self):
        # Grounding guard: no other MBTA line should appear in the output.
        text = self.provider.personalize_alert(BUNDLE)
        for foreign in ("Red", "Orange", "Blue", "Ashmont", "Alewife"):
            self.assertNotIn(foreign, text)

    def test_includes_observed_extra_when_baseline_present(self):
        bundle = dict(BUNDLE, baseline={"typical_delay_min": 3, "observed_extra_min": 10})
        text = self.provider.personalize_alert(bundle)
        self.assertIn("10 extra", text)


if __name__ == "__main__":
    unittest.main()
