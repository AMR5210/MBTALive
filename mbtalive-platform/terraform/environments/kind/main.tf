# Local dev/test environment. Not a portability-proof substrate (kind isn't a
# cloud), but it exercises the exact same module.platform used by
# environments/aws and environments/gke, which is the point: if it works here,
# swapping in a real cloud substrate is a provider-config change only.
terraform {
  required_version = ">= 1.7.0"
  required_providers {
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
}

# kind clusters authenticate via the client cert baked into kubeconfig by
# `kind create cluster` - no exec plugin needed, unlike the AWS/GKE environments.
provider "kubernetes" {
  config_path    = "~/.kube/config"
  config_context = "kind-mbtalive-dev"
}

provider "helm" {
  kubernetes {
    config_path    = "~/.kube/config"
    config_context = "kind-mbtalive-dev"
  }
}

provider "kubectl" {
  config_path    = "~/.kube/config"
  config_context = "kind-mbtalive-dev"
}

# No port-forward juggling needed for this one, unlike environments/aws|gke:
# kind's Vault is already reachable at this address via a plain
# `kubectl port-forward svc/vault -n vault 8200:8200`, run the same way as
# every other locally-forwarded service in this repo.
provider "vault" {
  address = "http://127.0.0.1:8200"
}

module "platform" {
  source = "../../modules/platform"
  providers = {
    helm       = helm
    kubernetes = kubernetes
    kubectl    = kubectl
    vault      = vault
  }

  storage_class                  = "standard" # kind's built-in rancher.io/local-path StorageClass
  kafka_broker_count             = 3
  kafka_replication_factor       = 2 # 3 brokers but keep min.insync.replicas headroom on a laptop-sized cluster
  postgres_instances             = 1
  minio_server_count             = 1
  grafana_admin_password         = var.grafana_admin_password
  alertmanager_slack_webhook_url = var.alertmanager_slack_webhook_url
  vault_bootstrap_enabled        = var.vault_bootstrap_enabled

  # No vault_seal_hcl override (defaults to "" - modules/platform/vault.tf's
  # default Shamir seal) - kind has no cloud KMS to auto-unseal against.
  # docs/vault-bootstrap.sh's automation doesn't cover Shamir's manual
  # multi-key unseal dance; on kind specifically, that step is a human
  # running `vault operator init` + 3x `vault operator unseal` by hand
  # before the script's second-phase apply. Fine here - kind is dev/
  # iteration only, never a cloud deployment target (same standing scope
  # boundary as this platform's NetworkPolicy-enforcement gap on kind).

  # No llm_gateway_service_account_annotations (defaults to {}) - local dev
  # runs llm-gateway against Template (or Gemini, with a manually-created
  # Secret), never Bedrock.
}
