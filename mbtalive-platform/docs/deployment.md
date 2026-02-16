# Multi-cloud deployment

## Purpose

Everything else in this repo *argues* the platform layer is cloud-agnostic (the
substrate/platform Terraform split, zero AWS-specific resources outside
`modules/aws-eks`). This runbook is where that argument is exercised in
practice: the identical `module.platform` - same source, same Helm charts, same
values - stood up against AWS EKS first, then against GKE, with nothing
edited in between. This doc is the exact sequence to deploy to either cloud
without wasting cloud spend.

Followed end-to-end, this is also the teardown checklist - the two are the
same document because the dangerous mistakes (leaving a disk running, a
cluster half-destroyed) happen at the seams between "done" and "fully
de-provisioned."

## Before you start

- `terraform`, `kubectl`, `helm`, `docker`, `aws` CLI (authenticated), `gcloud`
  CLI (authenticated, with a project that has billing enabled and the
  `container.googleapis.com` and `compute.googleapis.com` APIs turned on).
- All `terraform apply`/`destroy` in this runbook are run by you, from your
  own machine, with your own credentials - not from an agent session. See the
  main README's "Status" note on why.
- Container images for all 4 services should already be in GHCR (pushed by
  the CI workflows in `.github/workflows/` on merge to `main`) before you
  start - don't wait on `docker build`.
- **Cost posture**: this stack is deliberately not optimized for long-running
  cost (single NAT gateway, small node counts, no HA) - environments are
  provisioned on demand and de-provisioned when idle to avoid standing cloud
  cost, so it is not meant to be left running unattended. Budget roughly 1-2
  hours to stand up AWS, stand up GKE alongside it, confirm the platform is
  identical on both, and tear both down.

## Deployment sequence

### 1. AWS EKS - primary substrate

First time only, per AWS account: create the Terraform state bucket and
initialize the backend (see "Terraform state backend" below for why this
is a separate one-time step, not part of every apply):

```sh
mbtalive-platform/docs/bootstrap-state-backend.sh aws
# then run the `terraform init -backend-config=...` command it prints
```

Standing this up now means running `docs/vault-bootstrap.sh`, not a bare
`terraform apply` - it wraps the two-phase apply Vault's one-time
`vault operator init` ceremony requires (see
`terraform/modules/platform/vault.tf`'s header comment for why this can't
be a single apply). Set `TF_VAR_grafana_admin_password` first so the script's
two `terraform apply` calls both pick it up:

```sh
export TF_VAR_grafana_admin_password="<pick one>"
mbtalive-platform/docs/vault-bootstrap.sh aws
```

Wait for the platform layer to be healthy before proceeding:

```sh
$(terraform output -raw kubeconfig_command)
kubectl -n mbtalive get kafka mbtalive -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}'
kubectl -n mbtalive get cluster.postgresql.cnpg.io mbtalive-db
kubectl -n observability rollout status deployment/kube-prometheus-stack-grafana
```

**What to verify on this substrate** (this is also what confirms the platform
actually works, independent of the portability story):

- The iOS app showing live arrivals/favorites pulling real MBTA data.
- `kubectl -n mbtalive port-forward svc/kube-prometheus-stack-grafana 3000:80`
  (deliberately no cloud LoadBalancer anywhere in this stack - see "Why no
  LoadBalancer Service" below) - the end-to-end-latency dashboard, live.
- A Tempo trace in Grafana's Explore view showing one request spanning
  `ingestion -> delay-detector -> sink-writer`, proving the cross-Kafka trace
  propagation is real, not just instrumented-but-unlinked spans.
- Kafka consumer lag panel, then `kubectl -n mbtalive delete pod
  <a delay-detector pod>` and watch the lag spike and recover as
  Kafka rebalances the partition to the surviving replica - a clear
  demonstration of the failover behavior.
- `docs/trigger-backup.sh`, then the object actually landing in
  the S3 bucket (`aws s3 ls s3://<cluster-name>-pg-backups/postgres/`) -
  proves the backup story isn't just a `ScheduledBackup` CR sitting there
  unexercised.
- `docs/restore-test.sh gp3` right after - a *second* Postgres cluster
  recovering live from that same bucket, `delay_events` actually coming
  back with data, and the measured RTO printed at the end. This is the
  step that turns "we have backups" into "we've proven we can recover
  from them" - see "Postgres backups" below for why that distinction
  matters and what the printed number actually means.
- `kubectl drain <node running account-service>`: the drain
  blocks on `account-service-pdb` (`min_available: 1`, one replica, no
  redundancy to spare) instead of silently evicting the app's only pod -
  cancel with `kubectl uncordon` afterward. See "Resource governance"
  below for why that's the correct behavior, not a bug.
- Push a change to any service, watch `kubectl argo rollouts get
  rollout <service> --watch` surge a canary pod and sit paused, then
  `kubectl argo rollouts promote <service>` (or `abort`, to show the other
  path) - see "Deployment gates" below for why this pause exists
  and what it's actually protecting against.

### 2. GKE - the second substrate

Do **not** tear down AWS yet. Stand up GKE alongside it:

First time only, per GCP project, same reasoning as AWS above:

```sh
mbtalive-platform/docs/bootstrap-state-backend.sh gke <your-gcp-project>
# then run the `terraform init -backend-config=...` command it prints
```

One thing to check on this specific `apply`, called out in
`modules/gke/main.tf`: GKE is documented to ship a ready-to-use
`standard-rwo` StorageClass by default (no CSI addon step needed, unlike
AWS's `gp3` - see the fix in `modules/aws-eks/main.tf`), but that claim was
never confirmed against a live cluster while building this - only AWS's
gap was actually hit and fixed. Confirm it before assuming the Postgres/
Kafka/MinIO PVCs will bind:

```sh
export TF_VAR_project_id="<your-gcp-project>"
export TF_VAR_grafana_admin_password="<pick one>"
mbtalive-platform/docs/vault-bootstrap.sh gke
```

```sh
$(terraform output -raw kubeconfig_command)
kubectl get storageclass standard-rwo   # if this 404s, create it before anything else - see the AWS gp3 fix for the pattern
kubectl -n mbtalive get kafka mbtalive
kubectl -n observability rollout status deployment/kube-prometheus-stack-grafana
```

**The actual proof**: pull up both `kubectl config get-contexts`
side by side, run the same `kubectl -n mbtalive get
pods` on each, and show the same Strimzi Kafka / CloudNativePG / Grafana
stack running on both, with a visible `diff` of zero between
`terraform/modules/platform`'s source across the two `terraform apply` runs
you just did - the module didn't change, only which substrate module
(`aws-eks` vs `gke`) supplied the cluster underneath it. This is the single
fact that makes the whole architecture argument land.

### 3. Teardown

`docs/teardown.sh <aws|gke|kind>` automates the exact order below for one
environment - run it once per substrate (`./teardown.sh aws` then
`./teardown.sh gke`). The manual version, if you'd rather run it by hand or
the script fails partway:

Order matters. Do this **before** destroying either cluster, on **both**
clusters:

```sh
kubectl delete namespace mbtalive observability vault --context <aws-context>
kubectl delete namespace mbtalive observability vault --context <gke-context>
```

#### Why this step isn't optional

CloudNativePG's Postgres cluster, Strimzi's Kafka brokers, and Vault's Raft
storage all use `StatefulSet`-style persistent storage. Deleting a Helm release (which is
what `terraform destroy` does) does **not** delete the PVCs a StatefulSet
created - Kubernetes leaves them on purpose, as a data-safety default. Both
clouds' default StorageClasses (`gp3` on EKS, `standard-rwo` on GKE) have
`reclaimPolicy: Delete`, so the underlying EBS volume / persistent disk *is*
deleted the moment its PVC is deleted - but only then. Skip this step, and
`terraform destroy` will happily tear down the cluster around those PVCs,
and the disks they point to become orphaned: no longer attached to anything,
invisible unless you go looking in the AWS/GCP console, and still billing.
Deleting the namespaces first forces the PVCs to delete, which triggers the
disk deletion, before there's no cluster left to do it from.

Then destroy each substrate:

```sh
cd mbtalive-platform/terraform/environments/aws && terraform destroy
cd mbtalive-platform/terraform/environments/gke && terraform destroy
```

#### Verify, don't assume

- AWS: `aws ec2 describe-volumes --filters Name=status,Values=available` -
  should return nothing tagged for this cluster. Check
  `aws ec2 describe-nat-gateways` and the EKS VPC too - if `terraform destroy`
  fails partway (the most common cause is a leftover ENI from the VPC CNI
  plugin still referencing the cluster's security group), the NAT gateway is
  the expensive thing to have missed.
- GCP: `gcloud compute disks list` - should show nothing tagged for this
  cluster. `gcloud container clusters list` should show it gone.
- Both consoles' billing/cost pages, next day: confirm the spike drops back
  to zero. This is the only step that actually proves it, the CLI checks
  above just prove there's nothing *currently visible* to delete.
- Vault's KMS unseal key is the one expected exception to "gone means gone":
  AWS enforces a minimum 7-day wait before a KMS key actually disappears
  (`aws_kms_key.vault_unseal`'s `deletion_window_in_days`), and GCP doesn't
  support deleting key rings/crypto keys through the API at all - it'll
  keep showing up in Cloud KMS indefinitely. Both are expected, not a leak;
  what actually stops billing is the underlying key material being
  destroyed, which `terraform destroy` does trigger.
- The Postgres backup bucket (`aws_s3_bucket.postgres_backups` /
  `google_storage_bucket.postgres_backups`) is `force_destroy = true` -
  `terraform destroy` empties and removes it along with everything else.
  That means backup history doesn't outlive the environment either; see
  "Postgres backups" below for why that's an accepted tradeoff here, not
  an oversight.
- The Terraform state bucket (`docs/bootstrap-state-backend.sh`) is the
  opposite case - it's expected to *still be there* after teardown. See
  "Terraform state backend" below for why that's deliberate, not a leak.

## Postgres backups

`terraform/modules/platform/backups.tf` wires CloudNativePG's Barman Cloud
Plugin to continuously archive WAL and take a daily `ScheduledBackup` to a
real S3/GCS bucket - IRSA/Workload Identity, no static credentials, same
pattern as Vault's KMS access. `docs/trigger-backup.sh` triggers an
on-demand one (see the AWS segment's checklist above).

Worth being explicit about the actual guarantee this buys: it protects
against a Postgres pod (or the whole cluster) dying *during* an environment's
lifetime, not across teardowns - the bucket is destroyed along with
everything else at teardown (`force_destroy = true`, same reasoning as
every other resource in this platform prioritizing a clean `terraform
destroy` over long-term retention). A deployment that actually needed
backups to outlive the cluster would manage that bucket in separate,
longer-lived Terraform state - a natural next step, not built here on
purpose, since these environments are ephemeral by choice for cost control
rather than meant to run indefinitely.

### RPO / RTO - measured, not asserted

A backup strategy nobody's ever restored from is an assumption, not a
guarantee. `docs/restore-test.sh` closes that gap: it stands up a
*second* CNPG `Cluster` that recovers from the same object store
`mbtalive-db` backs up to (via `bootstrap.recovery.source` + an
`externalClusters` entry pointing at the Barman Cloud Plugin - schema
confirmed against CNPG's own recovery docs and `ExternalCluster`'s Go API
type, since this is the newer plugin-based recovery path, not the
deprecated `backup.barmanObjectStore` one), waits for it to reach
`Ready`, checks that `delay_events` actually came back with data, times
the whole thing, then deletes itself.

- **RPO**: `platform/datastores/postgres-cluster.yaml.tpl` sets
  `archive_timeout: "60s"` - without it, Postgres only ships a WAL
  segment when one fills (16MB) or on an explicit switch, so a quiet
  period could leave far more than a minute unarchived. With it, worst
  case is **~60 seconds** of lost writes if the primary dies right
  before a segment switch - not "continuous" in the marketing sense, but
  a real, bounded number.
- **RTO**: whatever `docs/restore-test.sh` prints for a given run - it is
  deliberately not asserted as a fixed number here, since it depends on
  the base backup's size and how much WAL has to replay on top of it,
  both of which grow as the cluster accumulates data. Run it once
  per deployment and record the number that comes out, rather
  than trusting a stale estimate.

This is the same "prove it, don't assert it" standard the multi-cloud
portability check itself is built on - a `ScheduledBackup` CR that has never
actually been restored from tells you nothing about whether recovery
works.

## Resource governance

`terraform/modules/platform/resource-governance.tf` adds a namespace-wide
`ResourceQuota` + `LimitRange`, and a `PodDisruptionBudget` per app
Deployment and redis - before this, nothing stopped one runaway pod from
consuming all node capacity, and nothing protected any service's
availability during a node drain or cluster upgrade.

Kafka (Strimzi) and Postgres (CNPG) are deliberately not covered by these
PDBs - both operators already manage their own by default (CNPG's
`Cluster.spec.enablePDB` defaults to `true`; Strimzi generates one per
Kafka/ZooKeeper role unless explicitly disabled), confirmed against both
projects' source rather than assumed.

The quota is sized as a circuit breaker, not a tight budget: every figure
is roughly double the sum of every workload's current requests/limits in
this namespace, including KEDA's maximum fan-out on `delay-detector`/
`sink-writer`. Tighter would fail a legitimate deploy or KEDA scale-out on
"exceeded quota" exactly when it needs to succeed - the whole point is
catching something that's actually gone wrong (a leak, a misconfigured
replica count), not policing normal operation.

The PDBs split by whether a service actually has redundancy to protect:

- **`min_available: 1`** for the four single-replica app Deployments
  (`account-service`, `insights-api`, `llm-gateway`, `ingestion`) and
  redis. A PDB can't manufacture redundancy a lone pod doesn't have, but
  it does turn "a node drain silently kills your only replica" into "the
  drain blocks until someone makes a conscious call" - see the checklist
  entry above for what that looks like.
- **`max_unavailable: 1`** for `delay-detector`/`sink-writer` instead -
  KEDA can run either up to `var.keda_max_replicas` (5 by default), and
  `min_available: 1` there would let a mass node drain take all-but-one
  replica down simultaneously. `max_unavailable: 1` keeps a drain moving
  one pod at a time regardless of how many replicas currently exist -
  though at KEDA's floor of 1 replica, this offers the same no-redundancy
  tradeoff as the single-replica services above, not extra protection.

## Deployment gates

ArgoCD's `syncPolicy.automated{selfHeal:true}` (every `argocd/apps/*.yaml`)
means a push to `main` reaches the cluster on its own - including CI's own
auto-committed digest pins (see "Image pinning & signing" above). Before
this, that push reached **100% of a service's replicas immediately**, with
no pause and no human checkpoint in between "merged" and "fully deployed."

Every service's `k8s/deployment.yaml` is now an
[Argo Rollouts](https://argoproj.github.io/rollouts/) `Rollout`
(`terraform/modules/platform/argo-rollouts.tf` installs the controller),
not a plain `Deployment` - a near drop-in replacement, same
`replicas`/`selector`/`template` shape, using a basic canary strategy:

```yaml
strategy:
  canary:
    maxSurge: 1
    maxUnavailable: 0
    steps:
      - setWeight: 25
      - pause: {} # indefinite - no duration means it holds until promoted
```

One canary pod surges alongside the running stable one(s), then the
rollout pauses **indefinitely** - `kubectl argo rollouts get rollout
<service> --watch` to see it sitting there, then a human decides:
`kubectl argo rollouts promote <service>` continues it to 100%,
`kubectl argo rollouts abort <service>` rolls it back. That one mechanism
is both "canary" and "manual approval" - deliberately not metrics-gated
automated analysis (an `AnalysisTemplate` querying Prometheus for error
rate), since these environments don't carry a representative production
traffic pattern for automated analysis to judge against. A human checking
the Grafana/Tempo dashboards this platform already builds is the honest
gate here, not simulated automation pretending to decide on data that
doesn't exist yet.

No traffic-routing plugin (Gateway API weighted `HTTPRoute`, a service
mesh) is wired in - `setWeight` here only controls the canary/stable
**replica ratio**, with the existing `Service` in each `k8s/deployment.yaml`
load-balancing across whichever pods currently exist. That's a real
limitation worth being explicit about: at four of the six services'
current replica count of 1, `maxSurge: 1` mostly means "run one canary pod
next to the one stable pod, inspect it, then decide" rather than a
meaningful traffic percentage - genuine value (a bad build is caught
before it's your only replica), just less dramatic than a true weighted
split. `delay-detector`/`sink-writer` (KEDA-scaled up to
`var.keda_max_replicas`) get closer to the literal percentage as replica
count grows.

Install the CLI once, locally (`brew install argoproj/tap/kubectl-argo-rollouts`
on macOS; see [the install docs](https://argoproj.github.io/argo-rollouts/installation/#kubectl-plugin-installation)
for Linux/manual). ArgoCD itself needs no extra configuration to show a
`Rollout`'s health correctly - its `resource_customizations/argoproj.io/Rollout/health.lua`
ships embedded in the `argocd` binary, confirmed by reading ArgoCD's own
source rather than assumed, since this is exactly the kind of "does the
GitOps tool actually understand my custom resource" question worth
checking before relying on it.

## Terraform state backend

Every environment's Terraform state used to live purely on whichever
machine ran `apply` - no locking, and no remote copy to recover from if
that machine died or the terminal was killed mid-apply. That's exactly the
class of risk this platform has guarded against everywhere else: real,
billed cloud infrastructure with no reliable record of what Terraform
thinks actually exists.

`environments/aws/main.tf` now declares `backend "s3" {}` and
`environments/gke/main.tf` declares `backend "gcs" {}` - both intentionally
empty (partial configuration): bucket/key/region are supplied via
`terraform init -backend-config=...` instead of committed to this repo,
since this repo is meant to be cloned and run by more than one person, and
a hardcoded bucket name would only work for whoever created it first.
`docs/bootstrap-state-backend.sh <aws|gke>` creates that bucket (versioned,
encrypted, all public access blocked) and prints the exact `init` command
to use - run it once per AWS account / GCP project, not once per environment.

Locking differs by cloud, and both were verified against Terraform's own
source/changelog rather than assumed:

- **AWS**: `use_lockfile = true` - S3-native state locking via conditional
  writes, generally available as of Terraform 1.11.0 (this environment's
  `required_version` floor was bumped from this repo's usual `>= 1.7.0`
  specifically for this). No DynamoDB table - that pattern is what most
  existing examples still show, and it's the one this repo deliberately
  did *not* reach for.
- **GKE**: nothing extra to set - the GCS backend has always used the
  state object's own generation number as its lock, confirmed by reading
  Terraform's GCS backend client source.

The one deliberate exception to this whole platform's ephemeral-by-default
posture: the state bucket is **not** part of `docs/teardown.sh`, on
purpose, not by oversight. State has to outlive the infrastructure it
describes long enough to run `terraform destroy` against it - and since
the bucket lives outside `environments/aws|gke`'s own Terraform state
entirely (a plain script creates it, not a `resource` block in either
environment), `terraform destroy` in either directory has no way to reach
it even if that weren't the intent. It's a small, near-empty, versioned
bucket - cheap to leave running indefinitely, unlike everything else this
platform stands up.

## Alertmanager routing

Alertmanager's route used to send everything to a literal `receiver:
"null"` with zero configured integrations - `platform/observability/
slo-alerts.yaml`'s two real alerts (the E2E-latency SLO breach, and Kafka
consumer lag that's growing instead of draining) fired correctly and were
then silently discarded. The whole SLO-alerting investment was a no-op in
practice.

`platform/observability/alertmanager-config.yaml.tpl` (merged into
`kube-prometheus-stack`'s Helm values as an additional layer by
`terraform/modules/platform/observability.tf`, on top of the static
`kube-prometheus-stack-values.yaml`) routes both alerts to a Slack
incoming webhook instead, via `var.alertmanager_slack_webhook_url`
(`TF_VAR_alertmanager_slack_webhook_url` at apply time). Same "empty
string means disabled" convention already used for `vault_seal_hcl` and
`postgres_backup_destination_path`: leaving it unset preserves today's
silent-discard behavior exactly, since an Alertmanager receiver with zero
configured integrations is already a no-op - no special-casing needed. One
receiver, not a severity-tiered set, since both alerts are `severity:
warning` today; that's a natural extension if a `critical` alert is ever
added, not built here on spec.

The Slack webhook is a manually obtained external credential - same
category as `llm-gateway`'s `GEMINI_API_KEY` - not something this repo can
create for you: [create an incoming webhook](https://api.slack.com/messaging/webhooks)
in your workspace, then set `TF_VAR_alertmanager_slack_webhook_url` before
applying.

Worth being honest about what this does and doesn't prove: it proves the
routing is *wired*, not that the SLOs are realistic - actually seeing an
alert land in Slack means forcing p99 latency past 90s or consumer lag to
grow for a sustained 10 minutes, neither of which is as instantly
scriptable as `trigger-backup.sh` or deleting a pod. Worth doing once as a
sanity check (a firing test rule, or genuinely stressing the pipeline),
but not forced into the verification checklist above for that reason.

## Environment tiering

`environments/aws` and `environments/gke` both take a `var.tier`
(`"dev"` or `"demo"`, default `"demo"`) - not traditional dev/staging/prod
tiering. These are a smaller validation tier vs. a full-size tier, so a
third tier would be tiering for its own sake. What `tier` actually solves:
right now, validating a Terraform change means either the full-size
stand-up (expensive, slow) or falling back to `kind` (cheap, but with its
own known gaps - no real NetworkPolicy enforcement, no cloud KMS). `dev` is
a cheap way to check a change against **real** AWS/GKE without paying for
the full stack:

- `node_count`: 1 instead of 3 (`var.node_count` is ignored entirely in
  `dev` - a sandbox doesn't need fine control over it; `demo` still
  respects the variable, so the existing override keeps working).
- `keda_max_replicas`: 2 instead of 5.
- Postgres backups (bucket, IAM/Workload Identity binding, the
  `ObjectStore`/`ScheduledBackup` CRs) are skipped entirely in `dev` - one
  less real cost and one less thing to wait on for a stand-up whose whole
  point is a fast, disposable check.

`ingress_enabled` is deliberately **not** tier-driven - it's an
independent, explicit "is the Ingress capability needed right now" toggle,
not a dev-vs-demo distinction. Forcing it via tier would conflate two
orthogonal concerns.

```sh
terraform workspace new dev   # state isolation - the S3/GCS backend already
                               # namespaces state per workspace, no extra
                               # backend-config plumbing needed
terraform apply -var="tier=dev" -var="cluster_name=mbtalive-aws-dev" ...
```

Set `cluster_name` explicitly when using `dev` alongside an existing
`demo` stand-up - Terraform variable defaults can't reference each other,
so `tier` can't automatically rename `cluster_name` for you, and leaving
it unset risks a resource-name collision between the two.

## Why no LoadBalancer Service by default

Nothing in this stack provisions a cloud load balancer unless asked to -
Grafana, the app services, everything is `ClusterIP` by default, reached via
`kubectl port-forward`. This is deliberate, not an
oversight: an AWS NLB or GCP forwarding rule is another billable resource
that needs its own teardown step and its own failure mode if deleted out of
order. Avoiding an entire class of cloud resources here is a smaller, safer
surface for environments provisioned on demand and de-provisioned when idle -
worth saying explicitly if asked about it, since "why didn't you expose this
publicly" is a fair question with a good answer.

The capability does exist - `terraform/modules/platform/ingress.tf` (real
Ingress via Envoy Gateway/Gateway API, automated TLS via cert-manager) -
gated behind `ingress_enabled = false` by default for exactly the reason
above. Set it to
`true` only when a public entry point is actually needed; it provisions
a real LoadBalancer the moment it's applied, so it should come back down
(`ingress_enabled = false`, re-apply, or the full teardown below) before the
cluster sits idle.

## If something goes wrong mid-deploy

- `terraform apply` failing on the GKE run *after* AWS is already up: fine,
  the AWS deployment is still useful; fix GKE and re-run - `terraform apply`
  is idempotent, safe to retry.
- A pod stuck `Pending` (usually insufficient node capacity): bump
  `node_count` in the relevant `environments/*/variables.tf` call, i.e.
  `-var="node_count=4"`, before re-applying - cheaper than debugging a
  scheduler constraint interactively.
- If you're not confident teardown fully succeeded, re-run the verification
  commands above before wrapping up - re-checking costs nothing;
  an orphaned volume does not.
