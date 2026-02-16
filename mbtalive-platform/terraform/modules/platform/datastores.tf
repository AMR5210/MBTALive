resource "random_password" "db" {
  length  = 24
  special = false
}

# CloudNativePG's own bootstrap credential - not routed through Vault/ESO like
# everything else in this platform. CNPG's initdb bootstrap runs as part of
# Cluster creation, in the same apply as everything else (not gated behind
# var.vault_bootstrap_enabled); if this secret's source of truth were an
# ExternalSecret CR, a fresh cluster's Postgres bootstrap would race against -
# and normally lose to - Vault's own not-yet-completed init ceremony.
# sink-writer, insights-api, and account-service don't use this credential
# directly - see mbtalive-db-app-credentials below, which is Vault/ESO-backed
# so the app-facing and bootstrap credentials can have different lifecycles.
resource "kubernetes_secret" "db_credentials" {
  provider = kubernetes
  metadata {
    name      = "mbtalive-db-credentials"
    namespace = kubernetes_namespace.mbtalive.metadata[0].name
  }
  data = {
    username = "mbtalive"
    password = random_password.db.result
  }
  type = "kubernetes.io/basic-auth"
}

# The application-facing counterpart - same underlying username/password (this
# platform doesn't yet provision a distinct, lower-privilege Postgres role for
# apps; see services/insights-api/README.md's "shared credentials"
# simplification), delivered via Vault/ESO so
# sink-writer/insights-api/account-service pick up rotations made in Vault
# without a Terraform apply. Gated behind var.vault_bootstrap_enabled - see
# vault.tf.
resource "vault_kv_secret_v2" "db_app" {
  count    = var.vault_bootstrap_enabled ? 1 : 0
  provider = vault
  mount    = vault_mount.kv[0].path
  name     = "mbtalive/db-app"
  data_json = jsonencode({
    username = "mbtalive"
    password = random_password.db.result
  })
}

resource "kubectl_manifest" "db_app_external_secret" {
  count    = var.vault_bootstrap_enabled ? 1 : 0
  provider = kubectl
  yaml_body = yamlencode({
    apiVersion = "external-secrets.io/v1"
    kind       = "ExternalSecret"
    metadata = {
      name      = "db-app-credentials"
      namespace = kubernetes_namespace.mbtalive.metadata[0].name
    }
    spec = {
      secretStoreRef = { kind = "ClusterSecretStore", name = "vault" }
      target         = { name = "mbtalive-db-app-credentials" }
      data = [
        { secretKey = "username", remoteRef = { key = "mbtalive/db-app", property = "username" } },
        { secretKey = "password", remoteRef = { key = "mbtalive/db-app", property = "password" } },
      ]
    }
  })
  depends_on = [kubectl_manifest.vault_cluster_secret_store, vault_kv_secret_v2.db_app]
}

# Pinned to 0.29.0 (operator 1.30.0) because backups.tf's Barman Cloud Plugin
# backup architecture requires CNPG 1.26+ - see backups.tf's header comment.
resource "helm_release" "cnpg" {
  provider   = helm
  name       = "cnpg"
  repository = "https://cloudnative-pg.github.io/charts"
  chart      = "cloudnative-pg"
  namespace  = kubernetes_namespace.mbtalive.metadata[0].name
  version    = "0.29.0"
}

resource "kubectl_manifest" "postgres_cluster" {
  provider = kubectl
  yaml_body = templatefile("${path.module}/../../../platform/datastores/postgres-cluster.yaml.tpl", {
    namespace                   = var.namespace
    instances                   = var.postgres_instances
    storage_class               = var.storage_class
    service_account_annotations = var.postgres_service_account_annotations
    backup_object_store_name    = var.postgres_backup_destination_path != "" ? local.postgres_backup_object_store_name : ""
  })
  depends_on = [
    helm_release.cnpg,
    kubernetes_secret.db_credentials,
    kubectl_manifest.barman_cloud_plugin,
    kubectl_manifest.postgres_object_store,
  ]
}

resource "random_password" "minio_root_user" {
  length  = 16
  special = false
}

resource "random_password" "minio_root_password" {
  length  = 32
  special = false
}

resource "helm_release" "minio_operator" {
  provider   = helm
  name       = "minio-operator"
  repository = "https://operator.min.io/"
  chart      = "operator"
  namespace  = kubernetes_namespace.mbtalive.metadata[0].name
  version    = "6.0.4"
}

resource "kubectl_manifest" "minio_tenant" {
  provider = kubectl
  yaml_body = templatefile("${path.module}/../../../platform/datastores/minio-tenant.yaml.tpl", {
    namespace     = var.namespace
    server_count  = var.minio_server_count
    storage_class = var.storage_class
    root_user     = random_password.minio_root_user.result
    root_password = random_password.minio_root_password.result
  })
  depends_on = [helm_release.minio_operator]
}

# The Tenant CR's own secret (minio-tenant.yaml.tpl) is shaped for the MinIO
# server's config.env convention, not for envFrom in an application Deployment.
# This exposes the same credential pair as plain access_key/secret_key fields
# so services/sink-writer can consume it via Vault/ESO. No ordering risk here
# (unlike mbtalive-db-app-credentials above): nothing about MinIO's Tenant
# bootstrap depends on this secret, only sink-writer does.
resource "vault_kv_secret_v2" "minio_app" {
  count    = var.vault_bootstrap_enabled ? 1 : 0
  provider = vault
  mount    = vault_mount.kv[0].path
  name     = "mbtalive/minio-app"
  data_json = jsonencode({
    access_key = random_password.minio_root_user.result
    secret_key = random_password.minio_root_password.result
  })
}

resource "kubectl_manifest" "minio_app_external_secret" {
  count    = var.vault_bootstrap_enabled ? 1 : 0
  provider = kubectl
  yaml_body = yamlencode({
    apiVersion = "external-secrets.io/v1"
    kind       = "ExternalSecret"
    metadata = {
      name      = "minio-app-credentials"
      namespace = kubernetes_namespace.mbtalive.metadata[0].name
    }
    spec = {
      secretStoreRef = { kind = "ClusterSecretStore", name = "vault" }
      target         = { name = "mbtalive-datalake-app-credentials" }
      data = [
        { secretKey = "access_key", remoteRef = { key = "mbtalive/minio-app", property = "access_key" } },
        { secretKey = "secret_key", remoteRef = { key = "mbtalive/minio-app", property = "secret_key" } },
      ]
    }
  })
  depends_on = [kubectl_manifest.vault_cluster_secret_store, vault_kv_secret_v2.minio_app]
}
