# llm-gateway

Two consumer loops, one provider-agnostic LLM interface:

- **Alert summarizer** (`mbta-raw-alerts` -> `mbta-notifications`, kind
  `alert_summary`): rewrites MBTA's alert text as one plain
  English sentence.
- **Delay pattern detector** (`mbta-delay-events` -> `mbta-notifications`,
  kind `delay_prediction`): watches for a *cluster* of delay-events on the
  same route/direction (not every single one - that would just be noisy) and
  asks the provider to generate a human-readable heads-up.

Neither loop talks to the app directly - `mbta-notifications` is the handoff
point for whatever push-notification bridge (SNS -> APNs) picks it up next;
that delivery mechanism is the iOS app's concern, out of scope here.

## The provider boundary

`app/providers/base.py` defines `LLMProvider` with two methods. Any given
provider is inherently tied to whoever's API it calls - what's portable
instead is the *boundary* around it: everything in `main.py`,
`pattern_tracker.py`, and `wire.py` depends only on `LLMProvider`, never on
`boto3`, `requests`, or a specific model ID. Three implementations exist
today, chosen for three different reasons:

| Provider | Role | Why |
|---|---|---|
| `BedrockProvider` | **Default provider** (`LLM_PROVIDER=bedrock`) | Runs real text generation on Amazon Bedrock, not a placeholder. Defaults to Amazon Nova Lite (`BEDROCK_MODEL_ID`) to keep per-token cost low for a short-summary task; swap the model ID for a stronger one (e.g. Nova Pro) if quality matters more than cost. Needs IAM/IRSA, wired via Terraform (see Bedrock IAM below). |
| `GeminiProvider` | Complete, tested **alternative** (`LLM_PROVIDER=gemini`) | Google AI Studio's free tier needs only an API key - no billing account, no IAM - and its rate limit comfortably covers this service's real traffic. Kept available rather than removed: a second, differently-authenticated provider (API key vs. IRSA) is itself part of what proves the interface genuinely swaps, and costs nothing to keep since it's fully tested (`tests/test_gemini_provider.py`). Good fallback if the Bedrock IAM wiring isn't done yet, or the account has hit Bedrock quota. |
| `TemplateProvider` | Zero-dependency fallback (`LLM_PROVIDER=template`) | Deterministic string formatting, no network call at all. The code-level default in `app/config.py`, so the service can never fail to start for lack of an API key or cloud credentials - the deployed provider is instead set explicitly in `k8s/deployment.yaml`. |

Adding a fourth (Vertex AI, Azure OpenAI, a self-hosted vLLM/Ollama model
behind an OpenAI-compatible endpoint) means one new class next to the three
above, registered in `app/providers/__init__.py`'s `get_provider()` - never
a change to any of the consuming code.

## Pattern detection

`app/pattern_tracker.py` is dependency-free (no Kafka, no boto3): the core
piece of business logic in this service, and the focus of its tests, same rationale as
`delay-detector`'s `Evaluate()` and `sink-writer`'s `ShouldRecordArrival()` in
the Go services. A pattern fires when `PATTERN_MIN_EVENTS` delay-events land
on the same route+direction within `PATTERN_WINDOW_SECONDS`, then suppresses
re-firing for `PATTERN_COOLDOWN_SECONDS` so a sustained delay doesn't spam a
notification every few seconds.

## Bedrock IAM

`LLM_PROVIDER=bedrock` needs an IAM role scoped to `bedrock:InvokeModel`
(the Nova model only, least-privilege, not a wildcard `*` model ARN),
trust-bound via IRSA to the `llm-gateway` ServiceAccount. That's now wired up
in Terraform:

- `terraform/environments/aws/main.tf` - the `aws_iam_policy` and the
  `llm_gateway_bedrock_irsa` module (using
  `terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts-eks`,
  trust-bound to `modules/aws-eks`'s `oidc_provider_arn` output).
- `terraform/modules/platform/llm-gateway.tf` - the ServiceAccount itself.
  Deliberately **not** in the ArgoCD-synced `k8s/deployment.yaml` alongside
  the Rollout/ConfigMap/Service: the role ARN is AWS-account-specific and
  doesn't exist until *after* `terraform apply` creates the IAM role, so it
  can't be a static, committed YAML value the way everything else in that
  file is. Terraform creates this one resource; ArgoCD still owns everything
  that references it by name.
- On GKE/kind, the same variable
  (`llm_gateway_service_account_annotations`) defaults to `{}` - no AWS IAM
  identity is created or needed there, since Bedrock is AWS-only and those
  substrates run `llm-gateway` against Gemini/Template instead.

One thing still outside Terraform's reach: AWS requires explicitly enabling
access to the Amazon Nova model in the Bedrock console per account/region
before `InvokeModel` will work at all, a manual step regardless of IaC.
Verified by `terraform fmt` and (as far as this repo's dev sandbox can check
- see the main README's note on registry access) HCL parsing; not yet
verified by a real `terraform apply` against an AWS account.

## Getting a Gemini API key (alternative provider)

1. https://aistudio.google.com -> "Get API key" - free, no billing account.
2. `kubectl create secret generic llm-gateway-gemini-credentials --from-literal=api-key=<your-key> -n mbtalive`
3. Set `LLM_PROVIDER=gemini` in the ConfigMap - already points at the Secret above.

## Observability

`app/telemetry.py` is the Python-side counterpart to the Go services'
`internal/telemetry` packages - extracts the `traceparent` header from
consumed Kafka messages (continuing the trace from ingestion, through
delay-detector for the pattern path) and injects a fresh one onto published
notifications. Emits `llm_gateway_invoke_latency_seconds` (provider call
latency, labeled by provider and kind - a real Grafana panel showing Bedrock's
actual per-call latency/cost in operation, and directly comparable against
Gemini's if you switch providers) and `mbtalive_e2e_latency_seconds`
(original MBTA event -> generated notification, the final hop of the
platform's core SLO).

## Running locally

```sh
python3 -m venv .venv && . .venv/bin/activate
pip install -r requirements-dev.txt
pytest tests/ -v

KAFKA_BOOTSTRAP_SERVERS=localhost:9092 python -m app.main
```
