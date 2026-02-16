# Redis: a shared cache, not a system of record. Exists so delay-detector's
# schedule cache is shared across KEDA-scaled replicas instead of each replica
# independently refreshing from MBTA on its own timer - see
# services/delay-detector/internal/schedule/cache.go for the distributed-lock
# mechanism this enables.
#
# A hand-rolled Deployment/Service rather than a Helm chart (e.g. Bitnami's
# redis chart): this repo's dev sandbox can't reach charts.bitnami.com to
# verify that chart's values schema, and Redis's needs here are simple enough
# (single instance, no persistence, no HA) that a full chart's extra surface
# area buys nothing a dozen lines of plain Kubernetes resources don't already
# cover.
#
# The password is generated here (random_password) and written into Vault
# (vault.tf), not directly into a kubernetes_secret; the
# mbtalive-redis-credentials Secret this Deployment consumes is created by an
# ExternalSecret CR syncing it back out - see vault.tf's header comment. Gated
# behind var.vault_bootstrap_enabled: until Vault's one-time init ceremony has
# run, that Secret doesn't exist and this Deployment waits for it, like any pod
# referencing a not-yet-created Secret.

resource "random_password" "redis" {
  length  = 32
  special = false
}

resource "vault_kv_secret_v2" "redis" {
  count    = var.vault_bootstrap_enabled ? 1 : 0
  provider = vault
  mount    = vault_mount.kv[0].path
  name     = "mbtalive/redis"
  data_json = jsonencode({
    password = random_password.redis.result
    redis_conf = templatefile("${path.module}/../../../platform/redis/redis.conf.tpl", {
      password = random_password.redis.result
    })
  })
}

resource "kubectl_manifest" "redis_external_secret" {
  count    = var.vault_bootstrap_enabled ? 1 : 0
  provider = kubectl
  yaml_body = yamlencode({
    apiVersion = "external-secrets.io/v1"
    kind       = "ExternalSecret"
    metadata = {
      name      = "redis-credentials"
      namespace = kubernetes_namespace.mbtalive.metadata[0].name
    }
    spec = {
      secretStoreRef = { kind = "ClusterSecretStore", name = "vault" }
      target         = { name = "mbtalive-redis-credentials" }
      data = [
        { secretKey = "password", remoteRef = { key = "mbtalive/redis", property = "password" } },
        { secretKey = "redis.conf", remoteRef = { key = "mbtalive/redis", property = "redis_conf" } },
      ]
    }
  })
  depends_on = [kubectl_manifest.vault_cluster_secret_store, vault_kv_secret_v2.redis]
}

resource "kubernetes_deployment_v1" "redis" {
  provider = kubernetes
  metadata {
    name      = "redis"
    namespace = kubernetes_namespace.mbtalive.metadata[0].name
    labels    = { app = "redis" }
  }
  spec {
    replicas = 1 # a cache with no durability requirement isn't a service KEDA/HA concerns apply to
    selector {
      match_labels = { app = "redis" }
    }
    template {
      metadata {
        labels = { app = "redis" }
      }
      spec {
        container {
          name    = "redis"
          image   = "redis:7-alpine"
          command = ["redis-server", "/etc/redis/redis.conf"]

          port {
            container_port = 6379
            name           = "redis"
          }

          # REDISCLI_AUTH is read automatically by redis-cli (Redis 5+) -
          # lets the health probes below authenticate without putting the
          # password on the process command line, unlike a `redis-cli -a
          # <password>` probe would.
          env {
            name = "REDISCLI_AUTH"
            value_from {
              secret_key_ref {
                name = "mbtalive-redis-credentials"
                key  = "password"
              }
            }
          }

          volume_mount {
            name       = "config"
            mount_path = "/etc/redis"
            read_only  = true
          }

          resources {
            requests = { cpu = "100m", memory = "128Mi" }
            limits   = { cpu = "500m", memory = "256Mi" }
          }

          readiness_probe {
            exec {
              command = ["redis-cli", "ping"]
            }
            initial_delay_seconds = 5
          }
          liveness_probe {
            exec {
              command = ["redis-cli", "ping"]
            }
            initial_delay_seconds = 10
          }
        }

        volume {
          name = "config"
          secret {
            secret_name = "mbtalive-redis-credentials"
            items {
              key  = "redis.conf"
              path = "redis.conf"
            }
          }
        }
      }
    }
  }
}

resource "kubernetes_service_v1" "redis" {
  provider = kubernetes
  metadata {
    name      = "redis"
    namespace = kubernetes_namespace.mbtalive.metadata[0].name
  }
  spec {
    selector = { app = "redis" }
    port {
      port        = 6379
      target_port = 6379
      name        = "redis"
    }
  }
}
