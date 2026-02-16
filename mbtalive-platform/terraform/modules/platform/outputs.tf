output "namespace" {
  value = kubernetes_namespace.mbtalive.metadata[0].name
}

output "kafka_bootstrap_servers" {
  description = "In-cluster Kafka bootstrap address for the application services."
  value       = "mbtalive-kafka-bootstrap.${var.namespace}.svc.cluster.local:9092"
}

output "postgres_service" {
  value = "mbtalive-db-rw.${var.namespace}.svc.cluster.local:5432"
}

output "minio_service" {
  value = "minio.${var.namespace}.svc.cluster.local:80"
}

output "redis_service" {
  value = "redis.${var.namespace}.svc.cluster.local:6379"
}

output "grafana_service" {
  value = "kube-prometheus-stack-grafana.${var.observability_namespace}.svc.cluster.local"
}
