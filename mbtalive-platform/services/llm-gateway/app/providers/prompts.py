"""Shared prompt templates. Unlike the wire-type duplication between services
(to keep services independently deployable), these are shared across providers
*within* llm-gateway: the prompt is part of the interface's contract (what
each method asks the model to do), not provider-specific tuning, so
BedrockProvider and GeminiProvider diverging on the same inputs would be a bug.
"""

ALERT_SUMMARY_PROMPT = """You are summarizing a MBTA transit service alert for riders. \
Rewrite it as ONE short, plain-English sentence (max 25 words) a commuter can \
read in passing. No preamble, no quotes, just the sentence.

Header: {header}
Description: {description}
Effect: {effect}
Cause: {cause}"""

DELAY_PATTERN_PROMPT = """You are a transit rider notification system. A pattern of delays \
has been detected. Write ONE short, plain-English heads-up notification \
(max 30 words) explaining what's happening and what a rider should expect. \
No preamble, no quotes, just the notification text.

Route: {route_id} Line, direction {direction_id} (0=outbound, 1=inbound)
Recent delayed arrivals: {event_count}
Average delay: {avg_minutes} minutes
Worst severity observed: {worst_severity}"""
