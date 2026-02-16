variable "namespace" {
  description = "Kubernetes namespace the platform layer deploys into."
  type        = string
  default     = "mbtalive"
}

variable "observability_namespace" {
  type    = string
  default = "observability"
}

variable "storage_class" {
  description = "StorageClass name for PVCs. Differs by substrate (gp3 on EKS, standard-rwo on GKE) - passed in by the environment root module."
  type        = string
}

variable "kafka_broker_count" {
  description = "Number of Strimzi Kafka broker/controller nodes (KRaft dual-role)."
  type        = number
  default     = 3
}

variable "kafka_replication_factor" {
  type    = number
  default = 3
}

variable "kafka_partitions" {
  description = "Partitions per topic - one per MBTA subway route with headroom (Red, Orange, Blue, Green x4 branches, Mattapan, Silver)."
  type        = number
  default     = 12
}

variable "postgres_instances" {
  type    = number
  default = 1
}

variable "minio_server_count" {
  type    = number
  default = 1
}

variable "grafana_admin_password" {
  description = "Grafana admin password, supplied at apply time (e.g. TF_VAR_grafana_admin_password) - never committed."
  type        = string
  sensitive   = true
}

variable "alertmanager_slack_webhook_url" {
  description = "Slack incoming webhook URL Alertmanager routes platform/observability/slo-alerts.yaml's alerts to. Empty string (the default) means alerts are silently discarded, since a Slack app/webhook is a manually obtained external credential (like llm-gateway's GEMINI_API_KEY), not something this repo can create for you. Supplied at apply time (e.g. TF_VAR_alertmanager_slack_webhook_url), never committed."
  type        = string
  default     = ""
  sensitive   = true
}

variable "keda_min_replicas" {
  description = "Floor for KEDA-scaled consumers (delay-detector, sink-writer) - never scales to zero, since a Kafka consumer group with zero members means unbounded lag growth while nothing drains it."
  type        = number
  default     = 1
}

variable "keda_max_replicas" {
  type    = number
  default = 5
}

variable "keda_lag_threshold" {
  description = "Kafka consumer lag (messages per partition) that triggers KEDA to add a replica - see KEDA's kafka scaler docs for lagThreshold semantics."
  type        = number
  default     = 50
}

variable "llm_gateway_service_account_annotations" {
  description = <<-EOT
    Cloud-identity annotation for the llm-gateway ServiceAccount, e.g.
    { "eks.amazonaws.com/role-arn" = "<IRSA role ARN>" } on AWS so the pod
    can call Bedrock without static credentials. Empty by default - GKE and
    kind pass nothing, since Bedrock is AWS-only and those substrates run
    llm-gateway against Gemini/Template instead. Same pattern as
    storage_class: the value is substrate-specific, but the resource that
    consumes it stays in this cloud-agnostic module.
  EOT
  type        = map(string)
  default     = {}
}

variable "commute_notifier_service_account_annotations" {
  description = <<-EOT
    Cloud-identity annotation for the commute-notifier ServiceAccount, e.g.
    { "eks.amazonaws.com/role-arn" = "<IRSA role ARN>" } on AWS so the pod can
    call Bedrock without static credentials. Empty by default - GKE and kind
    pass nothing and run commute-notifier against Template instead. Same
    pattern as llm_gateway_service_account_annotations.
  EOT
  type        = map(string)
  default     = {}
}

variable "ingress_enabled" {
  description = <<-EOT
    Turns on a real Ingress (Envoy Gateway/Gateway API) + automated TLS
    (cert-manager, self-signed ClusterIssuer - see ingress.tf's header
    comment for why not Let's Encrypt, and why Gateway API instead of the
    now-retired ingress-nginx). Off by default: Envoy Gateway's Service is
    type LoadBalancer, a real, billed cloud resource the moment it exists,
    which doesn't belong in a normal apply while an environment's cloud
    resources are kept minimal for cost control. Flip to true only when a
    public entry point is actually needed.
  EOT
  type        = bool
  default     = false
}

variable "ingress_hostname" {
  description = <<-EOT
    Base hostname for the optional Gateway API listeners (ingress.tf) -
    insights-api and account-service are exposed at
    insights.<this>/account.<this>. Not a real, resolvable domain by
    default (this platform doesn't own one) - reach it via
    `curl --resolve <host>:443:<Envoy Gateway LoadBalancer IP>` or an
    /etc/hosts entry, the same technique used to reach any service without
    real DNS.
    Swap for a real owned domain (and the ClusterIssuer for an ACME one) to
    get real Let's Encrypt certs instead - nothing else here has to change.
  EOT
  type        = string
  default     = "mbtalive.demo"
}

variable "vault_ha_replicas" {
  description = "Vault server replica count (Raft integrated storage). 1 is enough to demonstrate real secret lifecycle management without the added complexity of a multi-node quorum; a production deployment would want 3+ for actual HA."
  type        = number
  default     = 1
}

variable "vault_seal_hcl" {
  description = <<-EOT
    Raw HCL `seal` stanza appended into Vault's server config, e.g.
    `seal "awskms" { region = "..." kms_key_id = "..." }`. Empty by default
    (kind/local dev) - Vault falls back to its default Shamir seal, needing
    a manual `vault operator unseal` after every restart, which is fine for
    a cluster nobody re-bootstraps mid-session. environments/aws and
    environments/gke override this with a real cloud-KMS-backed auto-unseal
    stanza instead - the ONLY cloud-specific piece of the whole Vault setup;
    everything else in vault.tf (secrets engines, policies, the Kubernetes
    auth method, ESO wiring) is identical regardless of which stanza ends up
    here.
  EOT
  type        = string
  default     = ""
}

variable "vault_service_account_annotations" {
  description = "Cloud-identity annotation for Vault's ServiceAccount (IRSA role ARN on AWS / Workload Identity GSA on GKE) so it can reach its cloud KMS auto-unseal key without static credentials. Same pattern as llm_gateway_service_account_annotations. Empty on kind, which has no cloud KMS to reach."
  type        = map(string)
  default     = {}
}

variable "vault_bootstrap_enabled" {
  description = <<-EOT
    Gates every Vault *configuration* resource in this module (KV secrets
    engine, Kubernetes auth method, policies, the actual secret values, and
    the ExternalSecret CRs that sync them into Kubernetes Secrets) - not
    Vault itself, which always deploys. False until the one-time
    `vault operator init` ceremony has actually happened (see
    docs/vault-bootstrap.sh) - a freshly applied Vault is unconfigured and
    sealed, and the `vault` provider has nothing valid to authenticate
    against yet. docs/vault-bootstrap.sh runs the real sequence: apply with
    this false, init Vault, then re-apply with this true.
  EOT
  type        = bool
  default     = false
}

variable "postgres_backup_destination_path" {
  description = <<-EOT
    Full barman-cloud destination path for Postgres backups/WAL archiving,
    e.g. "s3://mbtalive-aws-pg-backups/postgres" or
    "gs://mbtalive-gke-pg-backups/postgres". Empty by default (kind) -
    backups are simply not configured when this is unset, the same
    empty-string-means-disabled convention as var.vault_seal_hcl. No
    two-phase apply/bootstrap ceremony needed here, unlike Vault: the
    bucket and its IAM/Workload-Identity wiring are ordinary Terraform
    resources in environments/aws|gke, created in the same apply.
  EOT
  type        = string
  default     = ""
}

variable "postgres_backup_provider" {
  description = "Which credentials shape to render in the ObjectStore CR: \"s3\" or \"gcs\". Ignored when postgres_backup_destination_path is empty."
  type        = string
  default     = ""
  validation {
    condition     = contains(["", "s3", "gcs"], var.postgres_backup_provider)
    error_message = "postgres_backup_provider must be \"s3\", \"gcs\", or \"\"."
  }
}

variable "postgres_backup_retention" {
  description = "Barman retention policy for Postgres backups/WALs, e.g. \"30d\"."
  type        = string
  default     = "30d"
}

variable "postgres_backup_schedule" {
  description = "Cron schedule (CNPG format - includes a leading seconds field) for the recurring ScheduledBackup."
  type        = string
  default     = "0 0 3 * * *" # 03:00 daily
}

variable "postgres_service_account_annotations" {
  description = <<-EOT
    Cloud-identity annotation for CloudNativePG's own auto-created
    ServiceAccount (via Cluster.spec.serviceAccountTemplate) - IRSA role ARN
    on AWS / Workload Identity GSA on GKE - so the Barman Cloud Plugin
    sidecar running inside each Postgres pod can reach the backup bucket
    without static credentials. Same pattern as
    llm_gateway_service_account_annotations and
    vault_service_account_annotations. Empty on kind, which has no bucket
    to reach.
  EOT
  type        = map(string)
  default     = {}
}

variable "apns_auth_key_p8" {
  description = <<-EOT
    Contents of the Apple Push Notification service token-based auth key
    (.p8) used by apns-pusher to update Live Activities and send alerts over APNs.
    Unlike account-service's session key (generated per-cluster), this is an
    external credential minted in the Apple Developer portal - paste the .p8
    file's contents here (via a *.tfvars this repo gitignores, not the
    committed *.tfvars.example). Empty by default: leave it empty and the
    pusher runs in dry-run mode (logs pushes instead of sending). Delivered
    to the pod via Vault/ESO exactly like every other credential - only takes
    effect when var.vault_bootstrap_enabled is also true.
  EOT
  type        = string
  default     = ""
  sensitive   = true
}
