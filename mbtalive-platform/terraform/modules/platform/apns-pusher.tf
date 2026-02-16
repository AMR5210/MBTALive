# apns-pusher's APNs auth key (.p8). Unlike account-service's session key,
# this isn't generated here - it's an external Apple Developer credential
# supplied via var.apns_auth_key_p8. Same delivery path as every other app
# credential: written to Vault, then synced into a Kubernetes Secret by an
# ExternalSecret (see vault.tf's header). Gated behind
# var.vault_bootstrap_enabled AND a non-empty key - with no key, none of this
# is created and the service runs in dry-run mode.
#
# The non-secret APNs identifiers (Key ID, Team ID, bundle id, host) are plain
# ConfigMap values in services/apns-pusher/k8s/deployment.yaml, same category
# as account-service's APPLE_AUDIENCE - specific to an Apple account, not secret.

locals {
  apns_key_configured = var.vault_bootstrap_enabled && var.apns_auth_key_p8 != ""
}

resource "vault_kv_secret_v2" "apns_key" {
  count    = local.apns_key_configured ? 1 : 0
  provider = vault
  mount    = vault_mount.kv[0].path
  name     = "mbtalive/apns-key"
  data_json = jsonencode({
    auth_key_p8 = var.apns_auth_key_p8
  })
}

resource "kubectl_manifest" "apns_key_external_secret" {
  count    = local.apns_key_configured ? 1 : 0
  provider = kubectl
  yaml_body = yamlencode({
    apiVersion = "external-secrets.io/v1"
    kind       = "ExternalSecret"
    metadata = {
      name      = "apns-key"
      namespace = kubernetes_namespace.mbtalive.metadata[0].name
    }
    spec = {
      secretStoreRef = { kind = "ClusterSecretStore", name = "vault" }
      # Matches the secretName + key the Deployment's apns-key volume mounts.
      target = { name = "mbtalive-apns-key" }
      data = [
        { secretKey = "auth_key_p8", remoteRef = { key = "mbtalive/apns-key", property = "auth_key_p8" } },
      ]
    }
  })
  depends_on = [kubectl_manifest.vault_cluster_secret_store, vault_kv_secret_v2.apns_key]
}
