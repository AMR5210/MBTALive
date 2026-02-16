"""Run the sample alert + commute fixtures through the real matcher/enrich/
synthesize pipeline with the TemplateProvider - no Kafka, no Bedrock, no
cluster. Proves the fixtures actually match and produce a notification (so the
cluster injection in RUNBOOK.md will too), and doubles as a quick dev sanity
check after changing the matching logic.

    python3 testing/local_dryrun.py
"""

import json
import os
import sys
from datetime import datetime
from zoneinfo import ZoneInfo

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from app.pipeline import notifications_for  # noqa: E402
from app.providers.template import TemplateProvider  # noqa: E402
from app.wire import parse_alert_envelope, parse_commute_message  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))


def main() -> int:
    with open(os.path.join(HERE, "sample_commute.json"), "rb") as f:
        commute_raw = f.read()
    with open(os.path.join(HERE, "sample_alert.json"), "rb") as f:
        alert_raw = f.read()

    commute_id = json.loads(commute_raw)["commute"]["id"]
    parsed = parse_commute_message(commute_id.encode(), commute_raw)
    if parsed is None or parsed[1] is None:
        print("FAILED to parse sample_commute.json")
        return 1
    commute = parsed[1]

    route_key = json.loads(alert_raw).get("route_id", "unrouted")
    alert = parse_alert_envelope(alert_raw, route_key)
    if alert is None:
        print("FAILED to parse sample_alert.json")
        return 1

    now = datetime.now(ZoneInfo("America/New_York"))
    notes = notifications_for(alert, [commute], TemplateProvider(), now)

    if not notes:
        print("NO MATCH - the fixtures did not produce a notification")
        print(f"  alert route/entities: {alert.route_key} / {alert.informed_entities}")
        print(f"  commute: route={commute.route_id} dir={commute.direction_id} "
              f"active_days={sorted(commute.active_days)} today={now.isoweekday()}")
        return 1

    print(f"MATCH - {len(notes)} notification(s):\n")
    for note in notes:
        print(json.dumps(note, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
