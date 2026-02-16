# Continuous WAL archiving + scheduled base backups for the CloudNativePG
# cluster - without this, the on-time-performance/delay-event history
# sink-writer accumulates has exactly one copy, on exactly one PVC. Off by
# default (var.postgres_backup_destination_path = "" - kind, no cloud bucket
# to reach); environments/aws|gke set it to a real S3/GCS destination, the
# one cloud-specific piece of this whole file, same isolation pattern as
# Vault's KMS auto-unseal seal_hcl. Unlike Vault, this needs no bootstrap
# ceremony - the bucket and its IAM/Workload-Identity wiring are ordinary
# Terraform resources created in the same apply.
#
# Barman Cloud Plugin, not the in-core backup.barmanObjectStore stanza:
# CloudNativePG deprecated native Barman Cloud support in favor of this plugin
# architecture as of operator 1.26 (the CNPG chart is pinned to
# 0.29.0/operator 1.30.0 in datastores.tf for this). The plugin isn't
# published as a Helm chart - its project ships a single-file install manifest
# instead, fetched here via the `http` data source rather than vendoring a
# copy that would silently drift from upstream.

data "http" "barman_cloud_plugin_manifest" {
  url = "https://github.com/cloudnative-pg/plugin-barman-cloud/releases/latest/download/manifest.yaml"
}

locals {
  # Keyed by kind/name (not fetch-order position) so a future upstream
  # manifest reordering doesn't read as spurious resource replacement.
  # Splitting on a bare "---" line is barman-cloud-plugin's own manifest
  # convention - it assumes no value inside a document ever contains a bare
  # "---" line itself (low risk).
  barman_cloud_plugin_docs = {
    for doc in split("\n---\n", data.http.barman_cloud_plugin_manifest.response_body) :
    "${yamldecode(doc).kind}/${try(yamldecode(doc).metadata.name, "")}" => doc
    if trimspace(doc) != ""
  }

  # This ObjectStore's own name - referenced both here and by the Cluster
  # CR's plugins.parameters.barmanObjectName in datastores.tf's
  # kubectl_manifest.postgres_cluster.
  postgres_backup_object_store_name = "mbtalive-db-backups"

  postgres_backup_credentials = (
    var.postgres_backup_destination_path == "" ? {} :
    var.postgres_backup_provider == "s3" ? {
      s3Credentials = { inheritFromIAMRole = true }
      } : var.postgres_backup_provider == "gcs" ? {
      googleCredentials = { gkeEnvironment = true }
    } : {}
  )
}

# The Barman Cloud Plugin's own namespace, per its install manifest (not
# parameterized upstream - "cnpg-system" is a fixed name in every resource
# the manifest bundle defines, so this can't be var.namespace).
resource "kubernetes_namespace" "cnpg_system" {
  provider = kubernetes
  metadata {
    name = "cnpg-system"
  }
}

# The plugin bundle provisions its own self-contained cert-manager Issuer +
# two Certificates (mTLS between the CNPG operator and this plugin's sidecar) -
# it needs only cert-manager itself running, not the ClusterIssuer ingress.tf
# creates. So cert-manager.tf is unconditional, not gated behind
# var.ingress_enabled.
resource "kubectl_manifest" "barman_cloud_plugin" {
  for_each   = local.barman_cloud_plugin_docs
  provider   = kubectl
  yaml_body  = each.value
  depends_on = [kubernetes_namespace.cnpg_system, helm_release.cert_manager]
}

# One ObjectStore per backup destination - this platform has one (Postgres).
# The CRD is one-object-store-per-resource rather than a single global config,
# matching how MinIO/S3 buckets are usually scoped per workload.
resource "kubectl_manifest" "postgres_object_store" {
  count    = var.postgres_backup_destination_path != "" ? 1 : 0
  provider = kubectl
  yaml_body = yamlencode({
    apiVersion = "barmancloud.cnpg.io/v1"
    kind       = "ObjectStore"
    metadata = {
      name      = local.postgres_backup_object_store_name
      namespace = kubernetes_namespace.mbtalive.metadata[0].name
    }
    spec = {
      retentionPolicy = var.postgres_backup_retention
      configuration = merge(
        { destinationPath = var.postgres_backup_destination_path },
        local.postgres_backup_credentials
      )
    }
  })
  depends_on = [kubectl_manifest.barman_cloud_plugin]
}

# Recurring backup - the "auto" half of "both auto and manual backup
# options". backupOwnerReference: self ties each generated Backup object's
# lifecycle to this ScheduledBackup, so deleting the schedule cleans up
# after itself instead of leaving orphaned Backup objects around.
resource "kubectl_manifest" "postgres_scheduled_backup" {
  count    = var.postgres_backup_destination_path != "" ? 1 : 0
  provider = kubectl
  yaml_body = yamlencode({
    apiVersion = "postgresql.cnpg.io/v1"
    kind       = "ScheduledBackup"
    metadata = {
      name      = "mbtalive-db-scheduled-backup"
      namespace = kubernetes_namespace.mbtalive.metadata[0].name
    }
    spec = {
      schedule             = var.postgres_backup_schedule
      backupOwnerReference = "self"
      cluster              = { name = "mbtalive-db" }
      method               = "plugin"
      pluginConfiguration = {
        name       = "barman-cloud.cloudnative-pg.io"
        parameters = { barmanObjectName = local.postgres_backup_object_store_name }
      }
    }
  })
  depends_on = [kubectl_manifest.postgres_object_store]
}
