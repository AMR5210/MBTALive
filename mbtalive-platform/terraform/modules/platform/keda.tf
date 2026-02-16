# KEDA scales delay-detector and sink-writer on Kafka consumer lag - not
# ingestion (single-replica by design, see services/ingestion/README.md) and
# not llm-gateway (in-process PatternTracker state, see its README). Installed
# in the mbtalive namespace, matching where the two ScaledObjects' targets
# live, rather than a separate keda-system namespace - simpler for a platform
# this size, one less namespace to reason about during teardown.
resource "helm_release" "keda" {
  provider   = helm
  name       = "keda"
  repository = "https://kedacore.github.io/charts"
  chart      = "keda"
  namespace  = kubernetes_namespace.mbtalive.metadata[0].name
  version    = "2.16.1"
}

resource "kubectl_manifest" "delay_detector_scaledobject" {
  provider = kubectl
  yaml_body = templatefile("${path.module}/../../../platform/keda/delay-detector-scaledobject.yaml.tpl", {
    namespace     = var.namespace
    min_replicas  = var.keda_min_replicas
    max_replicas  = var.keda_max_replicas
    lag_threshold = var.keda_lag_threshold
  })
  depends_on = [helm_release.keda]
}

resource "kubectl_manifest" "sink_writer_scaledobject" {
  provider = kubectl
  yaml_body = templatefile("${path.module}/../../../platform/keda/sink-writer-scaledobject.yaml.tpl", {
    namespace     = var.namespace
    min_replicas  = var.keda_min_replicas
    max_replicas  = var.keda_max_replicas
    lag_threshold = var.keda_lag_threshold
  })
  depends_on = [helm_release.keda]
}
