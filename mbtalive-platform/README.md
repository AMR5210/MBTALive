# MBTALive Platform

A cloud-agnostic, event-driven data platform that sits alongside the [MBTALive](../MBTALive) iOS app.
The app talks directly to the MBTA V3 API for baseline real-time arrivals, this platform ingests the
same public MBTA data continuously and at scale to produce things a client alone can't: historical
on-time-performance analytics, predictive delay detection, and AI-generated rider notifications.

## Why this exists

The MBTA V3 API reports each train's current status in real time, but not history or analytics. This
platform adds that layer: every prediction, vehicle, and alert event for every subway route is streamed
through Kafka, joined against scheduled times to detect delays as they form, and summarized in plain
English by an LLM.

## Architecture

Two mostly-independent flows share the same Postgres and Vault: a streaming pipeline (MBTA
event → Kafka → delay detection → storage/notifications) and a request/response path (the iOS
app's reads and auth/commute-sync writes), both self-hosted, both running inside the same
Kubernetes cluster regardless of which cloud stood it up.

![MBTALive platform architecture](docs/architecture/architecture.png)

<sub>Rendered from [`docs/architecture/diagram.py`](docs/architecture/diagram.py) (mingrammer/diagrams; `pip install diagrams` + Graphviz). A text-based Mermaid version follows.</sub>

```mermaid
%%{init: {'flowchart': {'nodeSpacing': 40, 'rankSpacing': 60}}}%%
flowchart LR
    mbta(["MBTA V3 API"])
    ai(["LLM Provider (Bedrock / Gemini)"])
    apns(["APNs"])
    ios(["iOS App + Widgets"])

    subgraph k8s["Kubernetes Cluster (EKS or GKE, identical either way)"]
        envoy["Envoy Gateway"]

        subgraph api["Request / response path"]
            transit["transit-api (BFF)"]
            insights["insights-api"]
            account["account-service<br/>(auth + commute sync)"]
        end

        subgraph pipeline["Streaming pipeline"]
            ingestion["ingestion"]
            kafka[("Kafka")]
            delay["delay-detector"]
            sink["sink-writer"]
            llm["llm-gateway"]
            commute["commute-notifier"]
            pusher["apns-pusher"]
        end

        subgraph obs["Observability"]
            otel["OTel Collector"]
            prom["Prometheus"]
            graf["Grafana + Tempo"]
            slack["Slack alerts"]
        end

        pg[("Postgres / TimescaleDB")]
        redis[("Redis")]
        minio[("MinIO")]
        vault[("Vault + ESO")]
    end

    subgraph delivery["CI/CD · GitOps · IaC"]
        gha["GitHub Actions<br/>build · test · sign"]
        ghcr["GHCR"]
        argo["ArgoCD"]
        tf["Terraform<br/>EKS / GKE / kind"]
    end

    %% request / response path
    ios -- "arrivals · insights · auth (HTTPS)" --> envoy
    envoy --> transit
    envoy --> insights
    envoy --> account
    transit -- "REST proxy" --> mbta
    transit -- "hot cache (raw-predictions)" --> kafka
    transit <-- cache --> redis
    insights -- read --> pg
    account -- "read / write" --> pg

    %% streaming pipeline
    mbta -- "predictions / vehicles / alerts (SSE)" --> ingestion
    mbta -- schedules --> delay
    ingestion -- "raw-predictions, raw-vehicles, raw-alerts" --> kafka
    kafka -- raw-predictions --> delay
    delay -- delay-events --> kafka
    delay <-- "schedule cache" --> redis
    kafka -- "raw-*, delay-events" --> sink
    sink -- "delay_events, observed_arrivals" --> pg
    sink -- "raw archive" --> minio
    kafka -- "raw-alerts, delay-events" --> llm
    llm -- summarize --> ai
    llm -- notifications --> kafka
    kafka -- delay-events --> commute
    commute -- notifications --> kafka
    kafka -- notifications --> pusher
    pusher -- push --> apns
    apns -- alerts --> ios

    %% cross-cutting concerns (dashed)
    vault -. "secrets (ESO)" .-> api
    vault -. "secrets (ESO)" .-> pipeline
    api -. OTLP .-> otel
    pipeline -. OTLP .-> otel
    otel --> prom
    prom --> graf
    prom --> slack
    gha --> ghcr
    ghcr -. images .-> k8s
    argo -. sync .-> k8s
    tf -. provisions .-> k8s
```

A few details that aren't obvious from the diagram alone:

- **`delay-detector` calls MBTA twice, two different ways**: it consumes `raw-predictions` off
  Kafka (the event stream), but fetches *schedules* directly over REST, since schedules are
  slow-changing reference data, not an event stream, polling them through Kafka would be the
  wrong tool for data that isn't really "streaming."
- **`llm-gateway` reads and writes Kafka**: `raw-alerts`/`delay-events` in,
  `notifications` out, and touches no datastore at all, not even for the pattern-detection
  state it keeps (that's in-process; see `services/llm-gateway/README.md`).
- **Vault is the one node touching both lanes**: it's the only thing every secret-consuming
  service shares, regardless of which flow it's in.
- **`account-service` is one deployable, two responsibilities**: auth and commute sync are
  drawn as one box because they're one Go binary, not two; see
  `services/account-service/README.md`'s "Why one service, not 'auth-service' +
  'commute-sync-api'" for why they were never split.

## Design principle: cloud-agnostic by construction, not by claim

Terraform is split into two layers so the portability claim is structural, not asserted:

- **Substrate layer** (`terraform/modules/aws-eks`, `terraform/modules/gke`), the *only* place any
  cloud-specific API appears: VPC/networking, the managed Kubernetes control plane, node pools, IAM.
  Both modules expose the same interface (`cluster_name`, `node_count`, `region` in → `kubeconfig`,
  `cluster_endpoint` out).
- **Platform layer** (`platform/`), Kafka (Strimzi), observability (kube-prometheus-stack + Tempo),
  data stores (CloudNativePG/TimescaleDB, MinIO), and the application services. Expressed entirely as
  Kubernetes manifests / Helm releases. Zero cloud-provider API calls. Deployed identically regardless
  of which substrate module stood up the cluster underneath it.

This is proven, not just described: the same platform-layer release deploys unchanged to a local `kind`
cluster, to AWS EKS, and to GKE, same Helm values, no edits.

## Components

| Layer | Technology | Why |
|---|---|---|
| Cluster substrate | AWS EKS *or* GKE (Terraform modules, common interface) | The same platform layer runs on either cloud's managed Kubernetes |
| Streaming | Apache Kafka via Strimzi Operator, KRaft mode | Real upstream Apache Kafka in-cluster, the same streaming layer on any Kubernetes |
| Stream processing | Go consumer services (delay-detector, sink-writer) | Small, fast, cheap to run per-partition consumers |
| Read API | `insights-api` (Go) over the Postgres tables sink-writer writes | CQRS-lite split, a dedicated read path, not a read endpoint bolted onto the write-path service |
| Identity & sync | `account-service` (Go): Apple/Google Sign-In verification, own session JWTs, per-user commute sync | Login unlocks exactly one thing, commute reminders synced across devices, everything else in the app stays unauthenticated; see `services/account-service/README.md` |
| Storage | CloudNativePG (Postgres/TimescaleDB) + MinIO | S3-API-compatible object storage and time-series-friendly relational storage, both self-hosted |
| Shared cache | Redis (a plain Deployment, no Helm chart) | `delay-detector`'s schedule cache, made a shared cache with a distributed refresh lock specifically because KEDA-scaled replicas would otherwise each independently refresh from MBTA, see `services/delay-detector/README.md` |
| AI | LLM Gateway service (Python) fronting Amazon Bedrock | Provider swap (Vertex AI / Azure OpenAI / self-hosted vLLM) is a config change behind one interface, not a rewrite |
| Observability | OpenTelemetry → Prometheus, Grafana, Tempo (self-hosted via kube-prometheus-stack) | Vendor-neutral, self-hosted instrumentation, the same observability stack on any cluster |
| Deployment | Kubernetes (EKS/GKE) via Terraform + Helm, GitHub Actions CI, ArgoCD GitOps | Standard cloud-native delivery pipeline |
| Image pinning & signing | Every service's CI keylessly signs its pushed image with [cosign](https://github.com/sigstore/cosign) (GitHub OIDC identity, no key management), then pins that service's `k8s/deployment.yaml` to the exact signed digest and commits it back to `main` | `:latest` never actually reaches a cluster, what's deployed is always traceable to one specific, signed build, not whatever `:latest` happens to resolve to at pull time |
| Deployment gates | Argo Rollouts (`terraform/modules/platform/argo-rollouts.tf`), every service's `k8s/deployment.yaml` is a `Rollout`, not a plain `Deployment`, with a canary step that surges one pod then pauses indefinitely | ArgoCD's `syncPolicy.automated{selfHeal:true}` previously rolled every push to `main` out to 100% of replicas immediately, with no pause and no human checkpoint. `kubectl argo rollouts promote/abort <service>` is that checkpoint, canary and manual approval as one mechanism, not two |
| Terraform state backend | S3 (AWS, `use_lockfile` native locking) / GCS (GKE, built-in generation-based locking) via partial configuration, `docs/bootstrap-state-backend.sh` creates the bucket and prints the `terraform init -backend-config=...` command | State used to be 100% local: no locking, and no remote copy to recover from if the machine running `apply` died mid-way. Remote state is deliberately the one thing kept outside each environment's lifecycle, it has to outlive the infrastructure it describes so that infrastructure stays manageable end to end |
| Environment tiering | `var.tier` (`"dev"`/`"demo"`) on `environments/aws`/`gke`, smaller `node_count`/KEDA ceiling and no Postgres backup bucket in `dev` | Two sizes rather than a full dev/staging/prod ladder: `dev` is a low-cost way to validate a Terraform change against real cloud infra before a full-size stand-up, while the larger tier runs the complete footprint. Pair `dev` with a Terraform workspace (`terraform workspace new dev`) for state isolation |
| Alertmanager routing | Slack incoming webhook (`platform/observability/alertmanager-config.yaml.tpl`), `var.alertmanager_slack_webhook_url`, empty string (the default) means alerts are silently discarded, same as before this existed | `platform/observability/slo-alerts.yaml`'s two real alerts (E2E-latency SLO breach, growing Kafka consumer lag) fired correctly but routed to a literal `null` receiver, the whole SLO-alerting investment was a no-op. The webhook is a manually obtained external credential, same category as `llm-gateway`'s `GEMINI_API_KEY`, not something this repo generates for you |
| Autoscaling | KEDA, scaling `delay-detector`/`sink-writer` on Kafka consumer lag | Lag reflects whether a consumer is keeping up; CPU doesn't, a consumer blocked on I/O looks idle even while falling behind |
| Network security | Default-deny NetworkPolicies, explicit per-service allow-list (`terraform/modules/platform/network-policies.tf`) | The pod network was flat until this, any pod could reach Kafka/Postgres/Redis/MinIO directly. Enforced via EKS's native VPC CNI policy engine and GKE's Dataplane V2, inert without both, see the file's header comment |
| Resource governance | Namespace `ResourceQuota` + `LimitRange`, a `PodDisruptionBudget` per app service and redis (`terraform/modules/platform/resource-governance.tf`) | Nothing previously stopped one runaway pod from starving the namespace, or protected any service's availability during a node drain/upgrade. Kafka (Strimzi) and Postgres (CNPG) already manage their own PDBs by default, so this covers all nine app services + redis; quota is sized as a generous circuit breaker, not a tight budget, including KEDA's max fan-out |
| Ingress & TLS | Envoy Gateway (Gateway API) + cert-manager, self-signed `ClusterIssuer` (`terraform/modules/platform/ingress.tf`) | Off by default (`ingress_enabled = false`), a real Ingress means a real, billed cloud LoadBalancer the moment it exists, so it stays off in a normal apply and is one variable away when public ingress is actually needed. Gateway API, not ingress-nginx, the NGINX Ingress Controller was retired by Kubernetes SIG Network in March 2026 |
| Secrets management | Self-hosted HashiCorp Vault + External Secrets Operator (`terraform/modules/platform/vault.tf`) | Runs the same on any cluster, same rationale as Strimzi for Kafka. Auto-unseal via cloud KMS (AWS KMS / GCP KMS, the one cloud-specific touch point); requires the one-time `vault operator init` ceremony folded into `docs/vault-bootstrap.sh` |
| Postgres backups | CloudNativePG's Barman Cloud Plugin, continuous WAL archiving (`archive_timeout: 60s`) + a daily `ScheduledBackup` to S3/GCS, plus `docs/trigger-backup.sh` for an on-demand one (`terraform/modules/platform/backups.tf`) | Without this, the on-time-performance/delay-event history sink-writer accumulates lived on exactly one PVC. IRSA/Workload Identity, not static keys, same pattern as Vault's KMS access. Bucket destination is the one cloud-specific piece; the bucket is `force_destroy = true`, so `terraform destroy` cleans it up instead of leaving a billed bucket behind, a deliberate choice, not an oversight |
| Restore testing | `docs/restore-test.sh`, recovers a real second Postgres cluster from the backup bucket, verifies data, measures RTO, then cleans up after itself | A backup nobody's ever restored from is an assumption, not a guarantee; see "RPO / RTO" in `docs/deployment.md` for the actual bounded numbers this buys |
| Schema migrations | [golang-migrate](https://github.com/golang-migrate/migrate) in `sink-writer`/`account-service`, versioned `up`/`down` SQL pairs tracked in a `schema_migrations` table | Replaces re-running one `CREATE TABLE IF NOT EXISTS` file blind on every startup, that approach has no version history and no way back out of a bad schema change against live data. Rollback is a deliberate `migrate ... down` operator command, documented in each service's README, not something the service does to itself |

## Service boundaries

Ten deployables is a lot for one app, so each split is deliberate. A service
earns its own deployable only if it has an independent **scaling profile,
deploy cadence, failure/security boundary, data ownership, or runtime**. By
that test:

- **Principled splits**: `transit-api` (app edge; holds the MBTA key; own cache
  + scaling), `ingestion` (the one true singleton, a single MBTA SSE stream,
  run active/standby via leader election), `account-service` (auth + PII, a
  security *and* data boundary you want isolated), `insights-api` (the read side
  of the CQRS-lite split), `llm-gateway` (genuinely shared, both `insights-api`
  and `commute-notifier` use it), and the Kafka consumers `sink-writer`
  (I/O-bound writes) and `delay-detector` (CPU-bound joins) which scale
  independently on consumer lag.
- **The decide / deliver notification split**: `commute-notifier` decides
  *what* to send; the APNs pushers deliver it. That boundary is defensible.
- **The one over-split, since merged**: `push-bridge` (per-user alerts) and
  `live-activity-pusher` (Live Activity `ContentState`) were both "hold an APNs
  connection and send a push" (same cert, same connection pool, same failure
  mode), separated only by payload type. There was no scaling, ownership, or
  lifecycle reason for two deployables, so they are now one `apns-pusher`
  (`services/apns-pusher`), the notification-delivery half and the Live
  Activity half in one process. That took the platform from ten services to
  nine.

**Lean production shape.** With a small team and a real budget this collapses to
roughly five services, edge (`transit-api`), ingest (`ingestion`), one pipeline
worker (`delay-detector` + `sink-writer`), `account-service`, and one
notifications service (`commute-notifier` + `apns-pusher`, LLM call inline or
behind `llm-gateway` if reused elsewhere). The finer decomposition here is
intentional: the distributed-systems patterns this platform is built around,
per-consumer KEDA autoscaling, independent failure domains, and end-to-end
tracing across an async pipeline, read more clearly with the stages separated
than folded together.

## Kafka topic design

Topics are partitioned by MBTA **route ID** (8-16 partitions), not randomly, Kafka only guarantees
ordering within a partition, and correct delay-delta computation needs in-order events per route/trip.

- `mbta-raw-predictions`, `mbta-raw-vehicles`, `mbta-raw-alerts`, produced by `services/ingestion`
- `mbta-delay-events`, produced by `services/delay-detector`, consumed by `services/sink-writer` and
  `services/llm-gateway`'s pattern-detection path
- `mbta-notifications`, produced by `services/llm-gateway` (Bedrock-generated alert summaries and
  delay-pattern predictions) and `services/commute-notifier`, consumed by `services/apns-pusher` which delivers them to devices

Independent consumer groups (`delay-detector`, `sink-writer`, `llm-gateway-alerts`, `llm-gateway-delays`)
read these topics at their own pace, the core "decoupled, replayable" property of event-driven
architecture. A W3C trace context rides along as a Kafka message header on
every hop, so a single distributed trace spans the whole pipeline even though the services only ever
communicate through Kafka.

## CI/CD and deployment

GitHub Actions (`.github/workflows/`, repo root) gives each service its own path-filtered pipeline:
lint/vet/test/build on every PR, and on merge to `main`, a container image built and pushed to GHCR
(`ghcr.io/<owner>/mbtalive-<service>`), signed keylessly with [cosign](https://github.com/sigstore/cosign)
via the workflow's own GitHub Actions OIDC identity, no key management. The same job then pins that
service's `k8s/deployment.yaml` to the exact signed digest (`image: ...@sha256:...`) and commits that
change back to `main` itself (`[skip ci]`, so the pin commit doesn't re-trigger the workflow that made
it), `:latest` never actually reaches a cluster; what's deployed is always traceable to one specific,
signed build. Verify any running image with `cosign verify --certificate-identity-regexp
"^https://github.com/<owner>/<repo>/" --certificate-oidc-issuer
https://token.actions.githubusercontent.com ghcr.io/<owner>/mbtalive-<service>@<digest>`. A separate
`terraform-ci.yml` runs `terraform fmt`/`validate` across every module and environment, on GitHub's
runners this actually resolves the `terraform-aws-modules` registry modules, which this repo's own dev
sandbox couldn't do (network policy blocks `registry.terraform.io` there). `k8s-manifests-lint.yml`
validates every service's Kubernetes manifests and the ArgoCD Application CRs with `kubeconform`.

Terraform provisions infrastructure (cluster, Kafka, datastores, observability); it does not deploy
application code. That's `argocd/apps/`, one ArgoCD `Application` CR per service, each pointing at
that service's `k8s/` manifests in this repo. Once ArgoCD is installed on a target cluster,
`kubectl apply -f mbtalive-platform/argocd/apps/` starts it syncing; a new image landing in GHCR (via
CI) plus a manifest change is a `git push`, not a `terraform apply` or a manual `kubectl` command.

ArgoCD's `automated{selfHeal:true}` sync means that push reaches the cluster on its own, but it doesn't
reach *all* of it at once: every service's manifest is an [Argo Rollouts](https://argoproj.github.io/rollouts/)
`Rollout`, which surges one canary pod alongside the running one(s) and then pauses indefinitely -
`kubectl argo rollouts get rollout <service> --watch` to see it, `promote` or `abort` to decide its fate.
See "Deployment gates" in `docs/deployment.md` for the full rationale and the
`kubectl-argo-rollouts` plugin install command.

## Repo layout

```
.github/workflows/         # CI: per-service Go/Python pipelines, terraform fmt/validate, k8s manifest lint
mbtalive-platform/
├── terraform/
│   ├── modules/aws-eks/   # substrate: AWS-specific only
│   ├── modules/gke/       # substrate: GCP-specific only
│   └── environments/      # root modules wiring a substrate + the platform layer
├── platform/
│   ├── kafka/             # Strimzi Kafka CR, KafkaTopic CRs
│   ├── observability/     # kube-prometheus-stack values, Tempo, OTel Collector
│   └── datastores/        # CloudNativePG cluster, MinIO tenant
├── services/
│   ├── transit-api/       # Go: Backend-for-Frontend, owned /v1 REST + SSE, MBTA proxy + hot cache
│   ├── ingestion/         # Go: MBTA SSE -> Kafka producer
│   ├── delay-detector/    # Go: Kafka consumer -> delay-events
│   ├── sink-writer/       # Go: Kafka consumer -> Postgres/MinIO
│   ├── llm-gateway/       # Python: provider-agnostic LLM interface + Bedrock impl
│   ├── insights-api/      # Go: read-only HTTP API over sink-writer's Postgres tables
│   ├── account-service/   # Go: Apple/Google Sign-In verification + per-user commute sync
│   ├── commute-notifier/  # Python: matches commutes against delays -> notifications
│   └── apns-pusher/       # Go: delivers push notifications + Live Activity updates via APNs
├── argocd/apps/           # ArgoCD Application CRs - GitOps deploy target for the nine services above
├── kind/                  # local cluster config for dev/testing
└── docs/                  # runbooks: multi-cloud deployment, Vault bootstrap, backups & restore
```

## Status

All nine services, the full Terraform substrate/platform split, CI/CD, and observability are built and
tested, and the same platform layer deploys unchanged across `kind`, AWS EKS, and GKE. `docs/deployment.md`
is the end-to-end guide for standing the platform up on either cloud; `docs/teardown.sh` performs a clean
removal in the correct order (namespaces before cluster, so cloud disks aren't orphaned and left billing).
Infrastructure is provisioned with the operator's own cloud credentials, this repo produces the
Terraform/Helm/service code; it does not provision billed infrastructure on its own.
