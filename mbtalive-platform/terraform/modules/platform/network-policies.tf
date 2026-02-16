# Default-deny + explicit allow-list NetworkPolicies for the mbtalive
# namespace. Without them the pod network is flat and fully open - any pod can
# reach Kafka, Postgres, Redis, or MinIO directly, and any pod can reach any
# other pod's HTTP port. This file segments that.
#
# Composability note: Kubernetes NetworkPolicies are additive, not
# overriding - "default-deny-all" below and each service's "allow" policy
# both apply to the same pods simultaneously, and a connection is permitted
# if ANY matching policy allows it. There's no ordering/precedence to reason
# about.
#
# What this does NOT close by itself - the substrate has to actually enforce
# NetworkPolicy, which is not automatic:
#   - AWS EKS: the default VPC CNI ignores NetworkPolicy entirely unless its
#     network policy engine is turned on - see modules/aws-eks/main.tf's
#     vpc-cni addon configuration_values.
#   - GKE: requires Dataplane V2 (or the legacy Calico add-on) - see
#     modules/gke/main.tf's datapath_provider.
#   - Local kind (kind/cluster-config.yaml): its default CNI (kindnet)
#     enforces nothing. Kubernetes still accepts these policies, but traffic
#     isn't actually blocked - kind is dev/iteration only, never a cloud
#     deployment target.
#
# kubectl port-forward / kubectl exec bypass NetworkPolicy entirely (they
# tunnel through the kubelet directly, not the pod network path a CNI's policy
# engine intercepts) - the port-forward instructions for reaching insights-api
# / account-service / Grafana keep working.

locals {
  app_service_labels = ["ingestion", "delay-detector", "sink-writer", "insights-api", "llm-gateway", "account-service", "commute-notifier", "apns-pusher", "transit-api"]

  # Standard RFC1918 private ranges - excluded from the "internet egress"
  # rules below so allowing port 443 to 0.0.0.0/0 can never become an
  # allowance for unrestricted intra-cluster traffic on 443, regardless of
  # which CIDR a given environment's VPC uses. A fixed, portable idiom rather
  # than plumbing each environment's real vpc_cidr through - modules/platform
  # takes no cloud-specific input (see versions.tf's header comment).
  private_ranges = ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"]
}

resource "kubernetes_network_policy_v1" "default_deny_all" {
  provider = kubernetes
  metadata {
    name      = "default-deny-all"
    namespace = kubernetes_namespace.mbtalive.metadata[0].name
  }
  spec {
    pod_selector {}
    policy_types = ["Ingress", "Egress"]
  }
}

# Every pod needs this or nothing can resolve a Service DNS name, including the
# ones these very policies reference. Namespace-scoped only (not narrowed by a
# kube-dns podSelector): CoreDNS's exact pod labels are lower-risk to get
# slightly wrong than DNS breaking outright, and `kube-system` is a namespace
# this cluster doesn't otherwise grant special trust to.
resource "kubernetes_network_policy_v1" "allow_dns_egress" {
  provider = kubernetes
  metadata {
    name      = "allow-dns-egress"
    namespace = kubernetes_namespace.mbtalive.metadata[0].name
  }
  spec {
    pod_selector {}
    policy_types = ["Egress"]
    egress {
      to {
        namespace_selector {
          match_labels = {
            "kubernetes.io/metadata.name" = "kube-system"
          }
        }
      }
      ports {
        port     = 53
        protocol = "UDP"
      }
      ports {
        port     = 53
        protocol = "TCP"
      }
    }
  }
}

# Every app service pushes traces/metrics to the OTel Collector via OTLP -
# scoped to this platform's own service pods (matchExpressions below) rather
# than podSelector {}, so Kafka/Postgres/Redis/MinIO pods - which don't run
# this platform's OTel SDK code - aren't granted egress they'd never use.
resource "kubernetes_network_policy_v1" "allow_otel_egress" {
  provider = kubernetes
  metadata {
    name      = "allow-otel-egress"
    namespace = kubernetes_namespace.mbtalive.metadata[0].name
  }
  spec {
    pod_selector {
      match_expressions {
        key      = "app"
        operator = "In"
        values   = local.app_service_labels
      }
    }
    policy_types = ["Egress"]
    egress {
      to {
        namespace_selector {
          match_labels = {
            "kubernetes.io/metadata.name" = var.observability_namespace
          }
        }
      }
      ports {
        port     = 4317
        protocol = "TCP"
      }
    }
  }
}

# ---- Per-service egress ----

resource "kubernetes_network_policy_v1" "ingestion_egress" {
  provider = kubernetes
  metadata {
    name      = "ingestion-egress"
    namespace = kubernetes_namespace.mbtalive.metadata[0].name
  }
  spec {
    pod_selector {
      match_labels = { app = "ingestion" }
    }
    policy_types = ["Egress"]
    egress {
      to {
        pod_selector {
          match_labels = { "strimzi.io/cluster" = "mbtalive" }
        }
      }
      ports {
        port     = 9092
        protocol = "TCP"
      }
      ports {
        port     = 9093
        protocol = "TCP"
      }
    }
    egress {
      # api-v3.mbta.com (the SSE stream this service consumes)
      to {
        ip_block {
          cidr   = "0.0.0.0/0"
          except = local.private_ranges
        }
      }
      ports {
        port     = 443
        protocol = "TCP"
      }
    }
    egress {
      # Kubernetes API server, for the active/standby leader-election Lease
      # (client-go). The API server is a private ClusterIP/endpoint, which the
      # public-443 rule above excludes - so allow 443 to the private ranges
      # here. Scoped to ingestion; no other service needs it.
      dynamic "to" {
        for_each = local.private_ranges
        content {
          ip_block {
            cidr = to.value
          }
        }
      }
      ports {
        port     = 443
        protocol = "TCP"
      }
    }
  }
}

resource "kubernetes_network_policy_v1" "delay_detector_egress" {
  provider = kubernetes
  metadata {
    name      = "delay-detector-egress"
    namespace = kubernetes_namespace.mbtalive.metadata[0].name
  }
  spec {
    pod_selector {
      match_labels = { app = "delay-detector" }
    }
    policy_types = ["Egress"]
    egress {
      to {
        pod_selector {
          match_labels = { "strimzi.io/cluster" = "mbtalive" }
        }
      }
      ports {
        port     = 9092
        protocol = "TCP"
      }
      ports {
        port     = 9093
        protocol = "TCP"
      }
    }
    egress {
      # The shared schedule cache - see services/delay-detector/README.md.
      to {
        pod_selector {
          match_labels = { app = "redis" }
        }
      }
      ports {
        port     = 6379
        protocol = "TCP"
      }
    }
    egress {
      # api-v3.mbta.com (hourly schedule refresh REST calls)
      to {
        ip_block {
          cidr   = "0.0.0.0/0"
          except = local.private_ranges
        }
      }
      ports {
        port     = 443
        protocol = "TCP"
      }
    }
  }
}

resource "kubernetes_network_policy_v1" "sink_writer_egress" {
  provider = kubernetes
  metadata {
    name      = "sink-writer-egress"
    namespace = kubernetes_namespace.mbtalive.metadata[0].name
  }
  spec {
    pod_selector {
      match_labels = { app = "sink-writer" }
    }
    policy_types = ["Egress"]
    egress {
      to {
        pod_selector {
          match_labels = { "strimzi.io/cluster" = "mbtalive" }
        }
      }
      ports {
        port     = 9092
        protocol = "TCP"
      }
      ports {
        port     = 9093
        protocol = "TCP"
      }
    }
    egress {
      to {
        pod_selector {
          match_labels = { "cnpg.io/cluster" = "mbtalive-db" }
        }
      }
      ports {
        port     = 5432
        protocol = "TCP"
      }
    }
    egress {
      to {
        pod_selector {
          match_labels = { "v1.min.io/tenant" = "mbtalive-datalake" }
        }
      }
      ports {
        port     = 80
        protocol = "TCP"
      }
    }
  }
}

resource "kubernetes_network_policy_v1" "insights_api" {
  provider = kubernetes
  metadata {
    name      = "insights-api"
    namespace = kubernetes_namespace.mbtalive.metadata[0].name
  }
  spec {
    pod_selector {
      match_labels = { app = "insights-api" }
    }
    policy_types = ["Ingress", "Egress"]
    egress {
      to {
        pod_selector {
          match_labels = { "cnpg.io/cluster" = "mbtalive-db" }
        }
      }
      ports {
        port     = 5432
        protocol = "TCP"
      }
    }
    ingress {
      # Only relevant when var.ingress_enabled = true (ingress.tf) - a no-op
      # otherwise, since the envoy-gateway-system namespace won't exist.
      # Envoy Gateway's default deployment mode puts its data-plane proxy
      # pods in the same namespace as the controller (envoy-gateway-system),
      # not a separate per-Gateway namespace - "Gateway Namespace Mode"
      # would change this, and isn't configured here. Doesn't affect the
      # port-forward path (bypasses NetworkPolicy entirely).
      from {
        namespace_selector {
          match_labels = {
            "kubernetes.io/metadata.name" = "envoy-gateway-system"
          }
        }
      }
      ports {
        port     = 8080
        protocol = "TCP"
      }
    }
  }
}

# transit-api is the platform's edge to MBTA's v3 API (Backend-for-Frontend).
# Egress: MBTA over public HTTPS (predictions + alerts REST calls), same
# 0.0.0.0/0-minus-private idiom as ingestion, plus Kafka for the hot-cache
# consumer (mbta-raw-predictions). Ingress: reached via Envoy Gateway when
# var.ingress_enabled = true (a no-op otherwise, bypassed by the port-forward
# path). DNS + OTLP egress come from the shared allow-dns-egress /
# allow-otel-egress policies (transit-api is in local.app_service_labels).
resource "kubernetes_network_policy_v1" "transit_api" {
  provider = kubernetes
  metadata {
    name      = "transit-api"
    namespace = kubernetes_namespace.mbtalive.metadata[0].name
  }
  spec {
    pod_selector {
      match_labels = { app = "transit-api" }
    }
    policy_types = ["Ingress", "Egress"]
    egress {
      # api-v3.mbta.com (predictions + alerts) - plain public HTTPS, no PrivateLink.
      to {
        ip_block {
          cidr   = "0.0.0.0/0"
          except = local.private_ranges
        }
      }
      ports {
        port     = 443
        protocol = "TCP"
      }
    }
    egress {
      # mbta-raw-predictions consumer for the hot cache (HOT_CACHE_ENABLED,
      # on by default) - serves /v1/predictions from the platform's own stream.
      to {
        pod_selector {
          match_labels = { "strimzi.io/cluster" = "mbtalive" }
        }
      }
      ports {
        port     = 9092
        protocol = "TCP"
      }
      ports {
        port     = 9093
        protocol = "TCP"
      }
    }
    ingress {
      # Only relevant when var.ingress_enabled = true (ingress.tf) - a no-op
      # otherwise, since the envoy-gateway-system namespace won't exist.
      # Doesn't affect the port-forward path (bypasses NetworkPolicy).
      from {
        namespace_selector {
          match_labels = {
            "kubernetes.io/metadata.name" = "envoy-gateway-system"
          }
        }
      }
      ports {
        port     = 8080
        protocol = "TCP"
      }
    }
  }
}

resource "kubernetes_network_policy_v1" "llm_gateway_egress" {
  provider = kubernetes
  metadata {
    name      = "llm-gateway-egress"
    namespace = kubernetes_namespace.mbtalive.metadata[0].name
  }
  spec {
    pod_selector {
      match_labels = { app = "llm-gateway" }
    }
    policy_types = ["Egress"]
    egress {
      to {
        pod_selector {
          match_labels = { "strimzi.io/cluster" = "mbtalive" }
        }
      }
      ports {
        port     = 9092
        protocol = "TCP"
      }
      ports {
        port     = 9093
        protocol = "TCP"
      }
    }
    egress {
      # bedrock-runtime.<region>.amazonaws.com and/or
      # generativelanguage.googleapis.com, depending on LLM_PROVIDER - both
      # are plain public HTTPS endpoints, no VPC PrivateLink configured here.
      to {
        ip_block {
          cidr   = "0.0.0.0/0"
          except = local.private_ranges
        }
      }
      ports {
        port     = 443
        protocol = "TCP"
      }
    }
  }
}

resource "kubernetes_network_policy_v1" "apns_pusher_egress" {
  provider = kubernetes
  metadata {
    name      = "apns-pusher-egress"
    namespace = kubernetes_namespace.mbtalive.metadata[0].name
  }
  spec {
    pod_selector {
      match_labels = { app = "apns-pusher" }
    }
    policy_types = ["Egress"]
    egress {
      # Consume mbta-notifications + mbta-device-tokens + mbta-raw-predictions.
      to {
        pod_selector {
          match_labels = { "strimzi.io/cluster" = "mbtalive" }
        }
      }
      ports {
        port     = 9092
        protocol = "TCP"
      }
      ports {
        port     = 9093
        protocol = "TCP"
      }
    }
    egress {
      # api.push.apple.com / api.sandbox.push.apple.com - APNs delivery. Plain
      # public HTTPS, no PrivateLink. (No-op while running dry-run.)
      to {
        ip_block {
          cidr   = "0.0.0.0/0"
          except = local.private_ranges
        }
      }
      ports {
        port     = 443
        protocol = "TCP"
      }
    }
  }
}

resource "kubernetes_network_policy_v1" "commute_notifier_egress" {
  provider = kubernetes
  metadata {
    name      = "commute-notifier-egress"
    namespace = kubernetes_namespace.mbtalive.metadata[0].name
  }
  spec {
    pod_selector {
      match_labels = { app = "commute-notifier" }
    }
    policy_types = ["Egress"]
    egress {
      # Consume mbta-raw-alerts + mbta-commutes, produce mbta-notifications.
      to {
        pod_selector {
          match_labels = { "strimzi.io/cluster" = "mbtalive" }
        }
      }
      ports {
        port     = 9092
        protocol = "TCP"
      }
      ports {
        port     = 9093
        protocol = "TCP"
      }
    }
    egress {
      # bedrock-runtime.<region>.amazonaws.com - the LLM synthesis call. Plain
      # public HTTPS, no VPC PrivateLink configured here (same as llm-gateway).
      to {
        ip_block {
          cidr   = "0.0.0.0/0"
          except = local.private_ranges
        }
      }
      ports {
        port     = 443
        protocol = "TCP"
      }
    }
  }
}

resource "kubernetes_network_policy_v1" "account_service" {
  provider = kubernetes
  metadata {
    name      = "account-service"
    namespace = kubernetes_namespace.mbtalive.metadata[0].name
  }
  spec {
    pod_selector {
      match_labels = { app = "account-service" }
    }
    policy_types = ["Ingress", "Egress"]
    egress {
      to {
        pod_selector {
          match_labels = { "cnpg.io/cluster" = "mbtalive-db" }
        }
      }
      ports {
        port     = 5432
        protocol = "TCP"
      }
    }
    egress {
      # Produce commute changes to the mbta-commutes topic (see internal/commutepub).
      to {
        pod_selector {
          match_labels = { "strimzi.io/cluster" = "mbtalive" }
        }
      }
      ports {
        port     = 9092
        protocol = "TCP"
      }
      ports {
        port     = 9093
        protocol = "TCP"
      }
    }
    egress {
      # appleid.apple.com/auth/keys and www.googleapis.com/oauth2/v3/certs -
      # see internal/identity.NewVerifier.
      to {
        ip_block {
          cidr   = "0.0.0.0/0"
          except = local.private_ranges
        }
      }
      ports {
        port     = 443
        protocol = "TCP"
      }
    }
    ingress {
      # Only relevant when var.ingress_enabled = true (ingress.tf) - a no-op
      # otherwise, since the envoy-gateway-system namespace won't exist.
      # Envoy Gateway's default deployment mode puts its data-plane proxy
      # pods in the same namespace as the controller (envoy-gateway-system),
      # not a separate per-Gateway namespace - "Gateway Namespace Mode"
      # would change this, and isn't configured here. Doesn't affect the
      # port-forward path (bypasses NetworkPolicy entirely).
      from {
        namespace_selector {
          match_labels = {
            "kubernetes.io/metadata.name" = "envoy-gateway-system"
          }
        }
      }
      ports {
        port     = 8080
        protocol = "TCP"
      }
    }
  }
}

# ---- Datastore ingress ----

# Kafka: internal broker/controller mechanics (KRaft consensus, replication)
# use several ports beyond the two client-facing listeners this CR declares
# (kafka-cluster.yaml.tpl's "plain"/"tls" listeners) - Strimzi manages these
# internally and this repo doesn't enumerate them all. Rather than risk
# silently breaking KRaft by guessing every internal port, traffic among the
# node pool's own pods is fully trusted; only the documented client listener
# ports are restricted for everything else. This is the same reasoning
# CloudNativePG's policy below uses.
resource "kubernetes_network_policy_v1" "kafka_ingress" {
  provider = kubernetes
  metadata {
    name      = "kafka-ingress"
    namespace = kubernetes_namespace.mbtalive.metadata[0].name
  }
  spec {
    pod_selector {
      match_labels = { "strimzi.io/cluster" = "mbtalive" }
    }
    policy_types = ["Ingress"]
    ingress {
      from {
        pod_selector {
          match_labels = { "strimzi.io/cluster" = "mbtalive" }
        }
      }
    }
    ingress {
      from {
        pod_selector {
          match_expressions {
            key      = "app"
            operator = "In"
            values   = ["ingestion", "delay-detector", "sink-writer", "llm-gateway", "account-service", "commute-notifier", "apns-pusher", "transit-api"]
          }
        }
      }
      ports {
        port     = 9092
        protocol = "TCP"
      }
      ports {
        port     = 9093
        protocol = "TCP"
      }
    }
    ingress {
      # JMX Prometheus exporter port, Strimzi's own convention - not yet wired
      # via metricsConfig in kafka-cluster.yaml.tpl, but the Grafana dashboard
      # in observability/kube-prometheus-stack-values.yaml expects it.
      from {
        namespace_selector {
          match_labels = {
            "kubernetes.io/metadata.name" = var.observability_namespace
          }
        }
      }
      ports {
        port     = 9404
        protocol = "TCP"
      }
    }
  }
}

resource "kubernetes_network_policy_v1" "postgres_ingress" {
  provider = kubernetes
  metadata {
    name      = "postgres-ingress"
    namespace = kubernetes_namespace.mbtalive.metadata[0].name
  }
  spec {
    pod_selector {
      match_labels = { "cnpg.io/cluster" = "mbtalive-db" }
    }
    policy_types = ["Ingress"]
    ingress {
      # CloudNativePG's own instance-manager control traffic between
      # instances (streaming replication, its status/webhook API) - fully
      # trusted among the cluster's own pods, same reasoning as Kafka above.
      # A no-op at postgres_instances = 1, cheap to have correct if raised.
      from {
        pod_selector {
          match_labels = { "cnpg.io/cluster" = "mbtalive-db" }
        }
      }
    }
    ingress {
      from {
        pod_selector {
          match_expressions {
            key      = "app"
            operator = "In"
            values   = ["sink-writer", "insights-api", "account-service"]
          }
        }
      }
      ports {
        port     = 5432
        protocol = "TCP"
      }
    }
    ingress {
      # enablePodMonitor: true in datastores/postgres-cluster.yaml.tpl -
      # kube-prometheus-stack scrapes this directly, cross-namespace.
      from {
        namespace_selector {
          match_labels = {
            "kubernetes.io/metadata.name" = var.observability_namespace
          }
        }
      }
      ports {
        port     = 9187
        protocol = "TCP"
      }
    }
  }
}

resource "kubernetes_network_policy_v1" "redis_ingress" {
  provider = kubernetes
  metadata {
    name      = "redis-ingress"
    namespace = kubernetes_namespace.mbtalive.metadata[0].name
  }
  spec {
    pod_selector {
      match_labels = { app = "redis" }
    }
    policy_types = ["Ingress"]
    ingress {
      from {
        pod_selector {
          match_labels = { app = "delay-detector" }
        }
      }
      ports {
        port     = 6379
        protocol = "TCP"
      }
    }
  }
}

# v1.min.io/tenant is the MinIO Operator's documented label for a Tenant's
# pods (its own NetworkPolicy examples use this exact selector) - not verified
# against a live cluster, same caveat as modules/gke/main.tf's StorageClass
# comment.
resource "kubernetes_network_policy_v1" "minio_ingress" {
  provider = kubernetes
  metadata {
    name      = "minio-ingress"
    namespace = kubernetes_namespace.mbtalive.metadata[0].name
  }
  spec {
    pod_selector {
      match_labels = { "v1.min.io/tenant" = "mbtalive-datalake" }
    }
    policy_types = ["Ingress"]
    ingress {
      from {
        pod_selector {
          match_labels = { "v1.min.io/tenant" = "mbtalive-datalake" }
        }
      }
    }
    ingress {
      from {
        pod_selector {
          match_labels = { app = "sink-writer" }
        }
      }
      ports {
        port     = 80
        protocol = "TCP"
      }
    }
  }
}
