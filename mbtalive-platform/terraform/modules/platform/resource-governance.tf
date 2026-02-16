# ResourceQuota + LimitRange + PodDisruptionBudget for the mbtalive
# namespace: cap total resource use, and keep at least one replica of each
# service up during a node drain/upgrade.
#
# Kafka (Strimzi) and Postgres (CNPG) aren't covered by the PDBs below —
# both operators manage their own PDB by default (CNPG's
# Cluster.spec.enablePDB; Strimzi's Cluster Operator, per Kafka/ZooKeeper
# role). This file adds PDBs only for the workloads nothing else manages:
# the app Deployments plus the hand-rolled redis Deployment.

locals {
  # Sized generously above the sum of every workload's requests/limits
  # (including KEDA's max fan-out on delay-detector/sink-writer) — a circuit
  # breaker against a runaway pod, not a tight budget. Too tight would fail a
  # legitimate deploy or scale-out on "exceeded quota", so every figure below
  # is rounded well past the computed sum.
  #
  # Fixed-replica, 1 pod each: account-service, insights-api, llm-gateway,
  # ingestion, redis (hand-rolled), transit-api, commute-notifier, apns-pusher
  # (none KEDA-scaled) - real values from each k8s/deployment.yaml / redis.tf.
  # KEDA-scaled, up to var.keda_max_replicas pods each: delay-detector,
  # sink-writer.
  # Cluster-sized: Kafka (var.kafka_broker_count brokers), Postgres
  # (var.postgres_instances), MinIO (var.minio_server_count) - MinIO's
  # Tenant pods don't declare their own resources today, so they draw from
  # kubernetes_limit_range_v1.mbtalive's per-container defaults below; the
  # quota accounts for that default, not an unset value.
  resource_quota_computed_requests_cpu_millicores = (
    50 + 50 + 100 + 100 + 100 + 50 + 100 + 50 + # account-service, insights-api, llm-gateway, ingestion, redis, transit-api, commute-notifier, apns-pusher
    (100 + 100) * var.keda_max_replicas +       # delay-detector + sink-writer at max scale
    500 * var.kafka_broker_count +
    250 * var.postgres_instances +
    100 * var.minio_server_count # LimitRange default request, per MinIO pod
  )
  resource_quota_computed_requests_memory_mebibytes = (
    64 + 64 + 128 + 128 + 128 + 64 + 128 + 64 +
    (128 + 128) * var.keda_max_replicas +
    1024 * var.kafka_broker_count +
    512 * var.postgres_instances +
    128 * var.minio_server_count
  )
  resource_quota_computed_limits_cpu_millicores = (
    250 + 250 + 500 + 500 + 500 + 250 + 500 + 250 +
    (500 + 500) * var.keda_max_replicas +
    1000 * var.kafka_broker_count +
    1000 * var.postgres_instances +
    500 * var.minio_server_count
  )
  resource_quota_computed_limits_memory_mebibytes = (
    128 + 128 + 256 + 256 + 256 + 128 + 256 + 128 +
    (256 + 512) * var.keda_max_replicas +
    2048 * var.kafka_broker_count +
    1024 * var.postgres_instances +
    256 * var.minio_server_count
  )
}

# Default request/limit for any container in this namespace that doesn't
# declare its own. Every app service and redis set their own, so this is a
# safety net for them; it's load-bearing for MinIO's Tenant pods
# (platform/datastores/minio-tenant.yaml.tpl sets no resources block) and for
# anything added to this namespace later without its own requests/limits.
resource "kubernetes_limit_range_v1" "mbtalive" {
  metadata {
    name      = "mbtalive-defaults"
    namespace = kubernetes_namespace.mbtalive.metadata[0].name
  }
  spec {
    limit {
      type = "Container"
      default_request = {
        cpu    = "100m"
        memory = "128Mi"
      }
      default = {
        cpu    = "500m"
        memory = "256Mi"
      }
    }
  }
}

resource "kubernetes_resource_quota_v1" "mbtalive" {
  metadata {
    name      = "mbtalive-quota"
    namespace = kubernetes_namespace.mbtalive.metadata[0].name
  }
  spec {
    hard = {
      "requests.cpu"    = "${local.resource_quota_computed_requests_cpu_millicores * 2}m"
      "requests.memory" = "${local.resource_quota_computed_requests_memory_mebibytes * 2}Mi"
      "limits.cpu"      = "${local.resource_quota_computed_limits_cpu_millicores * 2}m"
      "limits.memory"   = "${local.resource_quota_computed_limits_memory_mebibytes * 2}Mi"
      # Generous headroom above the ~20 pods this namespace runs today at
      # KEDA's default max fan-out - catches a runaway ReplicaSet, not a
      # legitimate scale-out.
      "count/pods" = "60"
    }
  }
}

# min_available: 1 for every single-replica Deployment - can't manufacture
# redundancy a lone pod doesn't have, but it does turn "a node drain
# silently kills your only replica" into "the drain blocks until someone
# makes a conscious call" (temporarily scale up, or force-delete and accept
# the brief gap). max_unavailable: 1 for the two KEDA-scaled services
# instead - with up to var.keda_max_replicas pods, min_available: 1 would
# let a mass drain take all-but-one down at once; max_unavailable: 1 keeps
# drains moving one pod at a time regardless of current replica count.
resource "kubernetes_pod_disruption_budget_v1" "single_replica" {
  for_each = toset(["transit-api", "ingestion", "account-service", "insights-api", "llm-gateway", "commute-notifier", "apns-pusher", "redis"])

  metadata {
    name      = "${each.value}-pdb"
    namespace = kubernetes_namespace.mbtalive.metadata[0].name
  }
  spec {
    min_available = 1
    selector {
      match_labels = { app = each.value }
    }
  }
}

resource "kubernetes_pod_disruption_budget_v1" "keda_scaled" {
  for_each = toset(["delay-detector", "sink-writer"])

  metadata {
    name      = "${each.value}-pdb"
    namespace = kubernetes_namespace.mbtalive.metadata[0].name
  }
  spec {
    max_unavailable = 1
    selector {
      match_labels = { app = each.value }
    }
  }
}
