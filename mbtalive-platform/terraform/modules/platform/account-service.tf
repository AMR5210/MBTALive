# account-service's own session-token signing key, generated once per cluster
# and never committed. An asymmetric RS256 keypair (not a shared secret) so
# this service and any future service can verify a session JWT without also
# being able to mint one.
#
# Apple/Google app-registration values (APPLE_AUDIENCE, GOOGLE_AUDIENCE) are
# not here: they aren't secrets or cloud-specific, just specific to whichever
# Apple/Google developer account this app is registered under - plain,
# user-edited values in services/account-service/k8s/deployment.yaml's
# ConfigMap, same category as that manifest's ghcr.io/OWNER placeholder.

resource "tls_private_key" "account_service_jwt" {
  algorithm = "RSA"
  rsa_bits  = 2048
}

# Delivered via Vault/ESO rather than a direct kubernetes_secret, same as
# every other application-facing credential in this platform - see vault.tf's
# header comment. Gated behind var.vault_bootstrap_enabled.
resource "vault_kv_secret_v2" "account_service_jwt" {
  count    = var.vault_bootstrap_enabled ? 1 : 0
  provider = vault
  mount    = vault_mount.kv[0].path
  name     = "mbtalive/account-service-jwt"
  data_json = jsonencode({
    private_key_pem = tls_private_key.account_service_jwt.private_key_pem
  })
}

resource "kubectl_manifest" "account_service_jwt_external_secret" {
  count    = var.vault_bootstrap_enabled ? 1 : 0
  provider = kubectl
  yaml_body = yamlencode({
    apiVersion = "external-secrets.io/v1"
    kind       = "ExternalSecret"
    metadata = {
      name      = "account-service-jwt-key"
      namespace = kubernetes_namespace.mbtalive.metadata[0].name
    }
    spec = {
      secretStoreRef = { kind = "ClusterSecretStore", name = "vault" }
      target         = { name = "mbtalive-account-service-jwt-key" }
      data = [
        { secretKey = "private_key_pem", remoteRef = { key = "mbtalive/account-service-jwt", property = "private_key_pem" } },
      ]
    }
  })
  depends_on = [kubectl_manifest.vault_cluster_secret_store, vault_kv_secret_v2.account_service_jwt]
}
