"""Shared prompt for the personalized commute heads-up. Shared across
providers (same reasoning as llm-gateway): the prompt is part of the
interface's contract, not provider-specific tuning, so Bedrock and any future
provider diverging on the same bundle would be a bug.
"""

COMMUTE_ALERT_PROMPT = """You are a transit rider's commute assistant. A service \
disruption affects a rider's saved commute. Using ONLY the facts below, write \
ONE short, plain-English, actionable heads-up (max 30 words). Name the line, \
and if useful suggest leaving by their usual leave-by time (or a little \
earlier). Do NOT invent routes, times, delays, or alternatives that are not in \
the facts. No preamble, no quotes - just the sentence.

Facts:
{facts}"""


def render_facts(bundle: dict) -> str:
    """Flatten the bundle into a compact, unambiguous facts block. Only
    includes optional enrichment (baseline/live) when present, so the model is
    never handed a blank it might narrate as real."""
    lines = [
        f"- Line: {bundle['line']} toward {bundle['direction']}",
        f"- Boarding at: {bundle['stop']}",
        f"- Disruption: {bundle['effect'].replace('_', ' ').lower()} "
        f"(cause: {bundle['cause'].replace('_', ' ').lower()}), severity {bundle['severity']}/10",
        f"- Alert text: {bundle['headline']}",
        f"- Usual trip: leave by {bundle['usual_leave_by']}, arrive {bundle['usual_arrival']}",
    ]

    baseline = bundle.get("baseline")
    if baseline:
        lines.append(
            f"- Typical delay on this line at this time: {baseline.get('typical_delay_min')} min; "
            f"observed extra today: {baseline.get('observed_extra_min')} min"
        )

    live = bundle.get("live")
    if live:
        next_trains = ", ".join(f"{m} min" for m in live.get("next_trains_min", []))
        if next_trains:
            lines.append(f"- Next trains now: {next_trains}")

    return "\n".join(lines)
