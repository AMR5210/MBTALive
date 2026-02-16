terraform {
  required_version = ">= 1.7.0"
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 5.0"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 2.13"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.31"
    }
    kubectl = {
      source  = "alekc/kubectl"
      version = "~> 2.0"
    }
    vault = {
      source  = "hashicorp/vault"
      version = "~> 5.0"
    }
  }

  # Empty (partial configuration) - bucket/prefix are supplied via
  # `terraform init -backend-config=...`, not hardcoded here, since this repo
  # is cloned and run by more than one person and a committed bucket name would
  # only work for whoever created it first. docs/bootstrap-state-backend.sh
  # creates the bucket and prints the exact init command to use. Unlike the S3
  # backend in environments/aws, GCS needs no separate locking flag/table - its
  # backend uses the bucket object's own generation number as a lock. See
  # "Terraform state backend" in docs/deployment.md for the full reasoning,
  # including why this bucket - unlike everything else this platform provisions
  # - is kept when an environment is de-provisioned.
  backend "gcs" {}
}

provider "google" {
  project = var.project_id
  region  = var.region
}

# Same reasoning as environments/aws/main.tf's provider "vault" block -
# Vault is ClusterIP-only, reached via the port-forward
# docs/vault-bootstrap.sh sets up. Identical on both clouds; only the seal
# stanza below differs.
provider "vault" {
  address = "http://127.0.0.1:8200"
}

# Everything var.tier actually changes, in one place - identical reasoning to
# environments/aws/main.tf's tier_defaults. "dev" ignores var.node_count
# entirely (a cheap sandbox doesn't need fine node-count control) - "demo"
# respects it, so the override works for anyone wanting a bigger/smaller
# full-size cluster. ingress_enabled is NOT tier-driven, same reasoning as the
# AWS side.
locals {
  tier_defaults = {
    dev = {
      node_count               = 1
      keda_max_replicas        = 2
      postgres_backups_enabled = false
    }
    demo = {
      node_count               = var.node_count
      keda_max_replicas        = 5
      postgres_backups_enabled = true
    }
  }[var.tier]
}

module "substrate" {
  source = "../../modules/gke"

  cluster_name = var.cluster_name
  project_id   = var.project_id
  region       = var.region
  node_count   = local.tier_defaults.node_count
  labels = {
    project   = "mbtalive-platform"
    substrate = "gke"
    tier      = var.tier
  }
}

# Auth via a short-lived gcloud access token - the only GCP-specific thing in
# this file. This is the direct counterpart to the `aws eks get-token` exec
# block in environments/aws/main.tf; module.platform is identical either way.
locals {
  exec_auth = {
    api_version = "client.authentication.k8s.io/v1beta1"
    command     = "gke-gcloud-auth-plugin"
  }
}

provider "kubernetes" {
  host                   = module.substrate.cluster_endpoint
  cluster_ca_certificate = base64decode(module.substrate.cluster_ca_certificate)
  exec {
    api_version = local.exec_auth.api_version
    command     = local.exec_auth.command
  }
}

provider "helm" {
  kubernetes {
    host                   = module.substrate.cluster_endpoint
    cluster_ca_certificate = base64decode(module.substrate.cluster_ca_certificate)
    exec {
      api_version = local.exec_auth.api_version
      command     = local.exec_auth.command
    }
  }
}

provider "kubectl" {
  host                   = module.substrate.cluster_endpoint
  cluster_ca_certificate = base64decode(module.substrate.cluster_ca_certificate)
  load_config_file       = false
  exec {
    api_version = local.exec_auth.api_version
    command     = local.exec_auth.command
  }
}

# Vault's auto-unseal key. Unlike AWS KMS keys, GCP KMS key rings and crypto
# keys can't be deleted through the API at all - `terraform destroy` only
# schedules the underlying key material for destruction; the KeyRing/CryptoKey
# resource names remain visible in the project indefinitely (a GCP KMS
# limitation). Worth knowing before assuming teardown removes every trace (see
# docs/teardown.sh) - this project will always show a (by-then-inert) key ring
# in Cloud KMS.
resource "google_kms_key_ring" "vault_unseal" {
  name     = "${var.cluster_name}-vault-unseal"
  location = "global"
}

resource "google_kms_crypto_key" "vault_unseal" {
  name     = "vault-unseal"
  key_ring = google_kms_key_ring.vault_unseal.id
}

resource "google_service_account" "vault" {
  account_id   = "${var.cluster_name}-vault-unseal"
  display_name = "Vault auto-unseal (${var.cluster_name})"
}

resource "google_kms_crypto_key_iam_member" "vault_unseal" {
  crypto_key_id = google_kms_crypto_key.vault_unseal.id
  role          = "roles/cloudkms.cryptoKeyEncrypterDecrypter"
  member        = "serviceAccount:${google_service_account.vault.email}"
}

# Binds the GCP service account above to Vault's Kubernetes ServiceAccount
# (vault:vault, named explicitly in modules/platform/vault.tf) via Workload
# Identity - GCP's equivalent of AWS's IRSA.
resource "google_service_account_iam_member" "vault_workload_identity" {
  service_account_id = google_service_account.vault.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "serviceAccount:${var.project_id}.svc.id.goog[vault/vault]"
}

# The one cloud-specific piece of the whole Vault setup - see
# modules/platform/variables.tf's vault_seal_hcl description. Everything
# else (secrets engines, policies, the Kubernetes auth method, ESO) is
# identical to environments/aws's.
locals {
  vault_seal_hcl = <<-EOT
    seal "gcpckms" {
      project    = "${var.project_id}"
      region     = "global"
      key_ring   = "${google_kms_key_ring.vault_unseal.name}"
      crypto_key = "${google_kms_crypto_key.vault_unseal.name}"
    }
  EOT
}

# Postgres backup destination. No bootstrap ceremony needed here (unlike
# Vault) - the bucket and Workload Identity binding are ordinary Terraform
# resources, ready the moment this apply finishes.
#
# count-gated on local.tier_defaults.postgres_backups_enabled - "dev" tier
# skips this bucket/binding entirely, same reasoning as environments/aws's
# aws_s3_bucket.postgres_backups.
#
# force_destroy = true is a tradeoff - same reasoning as
# environments/aws/main.tf's aws_s3_bucket.postgres_backups: without it,
# `terraform destroy` fails outright on a non-empty bucket, breaking the
# provision/de-provision workflow. Backup history doesn't survive teardown
# either way - this bucket protects against a Postgres pod dying *during* an
# environment's lifetime, not across teardowns.
resource "google_storage_bucket" "postgres_backups" {
  count = local.tier_defaults.postgres_backups_enabled ? 1 : 0

  name          = "${var.cluster_name}-pg-backups"
  location      = var.region
  force_destroy = true

  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
}

resource "google_service_account" "postgres_backups" {
  count = local.tier_defaults.postgres_backups_enabled ? 1 : 0

  account_id   = "${var.cluster_name}-pg-backups"
  display_name = "Postgres backups (${var.cluster_name})"
}

resource "google_storage_bucket_iam_member" "postgres_backups" {
  count = local.tier_defaults.postgres_backups_enabled ? 1 : 0

  bucket = google_storage_bucket.postgres_backups[0].name
  role   = "roles/storage.objectAdmin"
  member = "serviceAccount:${google_service_account.postgres_backups[0].email}"
}

# Bound to mbtalive:mbtalive-db - CloudNativePG auto-creates a ServiceAccount
# matching the Cluster resource's own name (see
# platform/datastores/postgres-cluster.yaml.tpl's metadata.name), annotated
# via that Cluster's serviceAccountTemplate rather than a separately
# Terraform-managed ServiceAccount resource - same Workload Identity
# mechanism as Vault above, applied to a different pod's identity.
resource "google_service_account_iam_member" "postgres_backups_workload_identity" {
  count = local.tier_defaults.postgres_backups_enabled ? 1 : 0

  service_account_id = google_service_account.postgres_backups[0].name
  role               = "roles/iam.workloadIdentityUser"
  member             = "serviceAccount:${var.project_id}.svc.id.goog[mbtalive/mbtalive-db]"
}

# This is the module that matters for multi-cloud portability: identical source,
# identical values, to terraform/environments/aws/main.tf's module.platform.
module "platform" {
  source = "../../modules/platform"
  providers = {
    helm       = helm
    kubernetes = kubernetes
    kubectl    = kubectl
    vault      = vault
  }

  storage_class                  = "standard-rwo"
  grafana_admin_password         = var.grafana_admin_password
  alertmanager_slack_webhook_url = var.alertmanager_slack_webhook_url
  keda_max_replicas              = local.tier_defaults.keda_max_replicas

  vault_seal_hcl          = local.vault_seal_hcl
  vault_bootstrap_enabled = var.vault_bootstrap_enabled
  vault_service_account_annotations = {
    "iam.gke.io/gcp-service-account" = google_service_account.vault.email
  }

  # No llm_gateway_service_account_annotations passed here (defaults to {}):
  # Bedrock is AWS-only, so llm-gateway on this substrate runs against
  # Gemini or Template instead - it needs no AWS IAM identity to do that,
  # just the GEMINI_API_KEY Secret documented in the service's README.

  postgres_backup_destination_path = local.tier_defaults.postgres_backups_enabled ? "gs://${google_storage_bucket.postgres_backups[0].name}/postgres" : ""
  postgres_backup_provider         = local.tier_defaults.postgres_backups_enabled ? "gcs" : ""
  postgres_service_account_annotations = local.tier_defaults.postgres_backups_enabled ? {
    "iam.gke.io/gcp-service-account" = google_service_account.postgres_backups[0].email
  } : {}

  depends_on = [module.substrate]
}
