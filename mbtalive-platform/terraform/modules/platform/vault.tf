# Self-hosted HashiCorp Vault + External Secrets Operator (ESO), the same
# rationale as running Kafka on Strimzi and Postgres on CloudNativePG: an
# in-cluster secrets service keeps the whole platform portable across clouds.
#
# ESO syncs Vault-held secrets into native Kubernetes Secret objects with the
# exact same names/keys the application Deployments reference (see redis.tf,
# datastores.tf, account-service.tf) - no application manifest has to know
# secrets come from Vault, with one exception (see datastores.tf's
# mbtalive-db-app-credentials comment).
#
# Vault itself always deploys as part of a normal apply - sealed and
# unconfigured, which is harmless. Everything below that actually configures
# Vault (the KV engine, the Kubernetes auth method, policies, the real secret
# values, and the ExternalSecret CRs) is gated behind
# var.vault_bootstrap_enabled, because none of it can happen before the
# one-time `vault operator init` ceremony - see docs/vault-bootstrap.sh, which
# runs the two-phase apply sequence this requires.

resource "kubernetes_namespace" "vault" {
  provider = kubernetes
  metadata {
    name = "vault"
  }
}

locals {
  # Auto-unseal (var.vault_seal_hcl non-empty, see environments/aws|gke) vs.
  # Vault's default Shamir seal (kind - empty string here is simply omitted,
  # HCL tolerates the blank line) - this one interpolation is the only
  # cloud-specific difference in this entire file.
  vault_raft_config = <<-EOT
    ui = true

    listener "tcp" {
      tls_disable      = 1
      address          = "[::]:8200"
      cluster_address  = "[::]:8201"
    }

    storage "raft" {
      path = "/vault/data"
    }

    service_registration "kubernetes" {}

    ${var.vault_seal_hcl}
  EOT

  vault_values = {
    injector = {
      # Not used - this platform delivers secrets via ESO (see below), not
      # Vault Agent sidecar injection. Disabling avoids running a component
      # nothing here depends on.
      enabled = false
    }
    server = {
      ha = {
        enabled  = true
        replicas = var.vault_ha_replicas
        raft = {
          enabled = true
          config  = local.vault_raft_config
        }
      }
      dataStorage = {
        enabled      = true
        storageClass = var.storage_class
      }
      serviceAccount = {
        # Named explicitly, not left to Helm's fullname template, so the
        # cloud-specific IRSA role / Workload Identity binding in
        # environments/aws|gke's main.tf (which needs to name this exact
        # ServiceAccount) isn't guessing at Helm's naming convention.
        name        = "vault"
        annotations = var.vault_service_account_annotations
      }
    }
  }
}

resource "helm_release" "vault" {
  provider   = helm
  name       = "vault"
  repository = "https://helm.releases.hashicorp.com"
  chart      = "vault"
  namespace  = kubernetes_namespace.vault.metadata[0].name
  version    = "0.34.0"

  values = [yamlencode(local.vault_values)]
}

resource "kubernetes_namespace" "external_secrets" {
  provider = kubernetes
  metadata {
    name = "external-secrets"
  }
}

resource "helm_release" "external_secrets" {
  provider   = helm
  name       = "external-secrets"
  repository = "https://charts.external-secrets.io"
  chart      = "external-secrets"
  namespace  = kubernetes_namespace.external_secrets.metadata[0].name
  version    = "0.20.3"

  set {
    name  = "installCRDs"
    value = "true"
  }
  # Named explicitly rather than left to the chart's fullname template, so
  # the Kubernetes auth backend role below (bound to this exact name) isn't
  # guessing at Helm's naming convention.
  set {
    name  = "serviceAccount.name"
    value = "external-secrets"
  }
}

# ---- Everything past this point requires an initialized, unsealed Vault ----

# One shared read-only policy for everything ESO needs - a single KV mount,
# not a policy per secret. Least-privilege still holds: this grants read on
# the data this platform's secrets live under, nothing else in Vault.
resource "vault_policy" "external_secrets_read" {
  count    = var.vault_bootstrap_enabled ? 1 : 0
  provider = vault
  name     = "mbtalive-external-secrets-read"
  policy   = <<-EOT
    path "secret/data/mbtalive/*" {
      capabilities = ["read"]
    }
  EOT
}

resource "vault_mount" "kv" {
  count    = var.vault_bootstrap_enabled ? 1 : 0
  provider = vault
  path     = "secret"
  type     = "kv-v2"
}

# Lets ESO's own ServiceAccount authenticate to Vault using the Kubernetes
# token it already has, rather than a static Vault token living in a
# Secret somewhere - the entire point of routing secrets through Vault in
# the first place would be undermined by then handing ESO a long-lived
# static credential to reach it with.
resource "vault_auth_backend" "kubernetes" {
  count    = var.vault_bootstrap_enabled ? 1 : 0
  provider = vault
  type     = "kubernetes"
}

resource "vault_kubernetes_auth_backend_config" "this" {
  count    = var.vault_bootstrap_enabled ? 1 : 0
  provider = vault
  backend  = vault_auth_backend.kubernetes[0].path
  # kubernetes_ca_cert/token_reviewer_jwt left unset: Vault runs in this same
  # cluster, and the Kubernetes auth method falls back to the CA cert and JWT
  # already mounted into Vault's own pod when validating tokens from that same
  # cluster - the common case this method is built around, and true here.
  kubernetes_host = "https://kubernetes.default.svc"
}

resource "vault_kubernetes_auth_backend_role" "external_secrets" {
  count                            = var.vault_bootstrap_enabled ? 1 : 0
  provider                         = vault
  backend                          = vault_auth_backend.kubernetes[0].path
  role_name                        = "external-secrets"
  bound_service_account_names      = ["external-secrets"]
  bound_service_account_namespaces = [kubernetes_namespace.external_secrets.metadata[0].name]
  token_policies                   = [vault_policy.external_secrets_read[0].name]
  token_ttl                        = 900 # 15m - ESO re-authenticates as needed, no reason for a long-lived token
}

resource "kubectl_manifest" "vault_cluster_secret_store" {
  count    = var.vault_bootstrap_enabled ? 1 : 0
  provider = kubectl
  yaml_body = yamlencode({
    apiVersion = "external-secrets.io/v1"
    kind       = "ClusterSecretStore"
    metadata   = { name = "vault" }
    spec = {
      provider = {
        vault = {
          server  = "http://vault.${kubernetes_namespace.vault.metadata[0].name}.svc.cluster.local:8200"
          path    = "secret"
          version = "v2"
          auth = {
            kubernetes = {
              mountPath = vault_auth_backend.kubernetes[0].path
              role      = vault_kubernetes_auth_backend_role.external_secrets[0].role_name
              serviceAccountRef = {
                name      = "external-secrets"
                namespace = kubernetes_namespace.external_secrets.metadata[0].name
              }
            }
          }
        }
      }
    }
  })
  depends_on = [helm_release.external_secrets, vault_kubernetes_auth_backend_role.external_secrets]
}
