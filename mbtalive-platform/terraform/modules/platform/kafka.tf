resource "kubernetes_namespace" "mbtalive" {
  provider = kubernetes
  metadata {
    name = var.namespace
  }
}

resource "helm_release" "strimzi" {
  provider   = helm
  name       = "strimzi-kafka-operator"
  repository = "https://strimzi.io/charts/"
  chart      = "strimzi-kafka-operator"
  namespace  = kubernetes_namespace.mbtalive.metadata[0].name
  version    = "0.43.0"

  set {
    name  = "watchNamespaces"
    value = "{${var.namespace}}"
  }
}

resource "kubectl_manifest" "kafka_cluster" {
  provider = kubectl
  for_each = toset(split("\n---\n", templatefile("${path.module}/../../../platform/kafka/kafka-cluster.yaml.tpl", {
    namespace          = var.namespace
    broker_count       = var.kafka_broker_count
    replication_factor = var.kafka_replication_factor
  })))
  yaml_body  = each.value
  depends_on = [helm_release.strimzi]
}

resource "kubectl_manifest" "kafka_topics" {
  provider = kubectl
  for_each = toset(split("\n---\n", templatefile("${path.module}/../../../platform/kafka/kafka-topics.yaml.tpl", {
    namespace          = var.namespace
    partitions         = var.kafka_partitions
    replication_factor = var.kafka_replication_factor
  })))
  yaml_body  = each.value
  depends_on = [kubectl_manifest.kafka_cluster]
}
