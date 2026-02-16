resource "kubernetes_namespace" "observability" {
  provider = kubernetes
  metadata {
    name = var.observability_namespace
  }
}

resource "helm_release" "kube_prometheus_stack" {
  provider   = helm
  name       = "kube-prometheus-stack"
  repository = "https://prometheus-community.github.io/helm-charts"
  chart      = "kube-prometheus-stack"
  namespace  = kubernetes_namespace.observability.metadata[0].name
  version    = "62.3.0"

  values = [
    file("${path.module}/../../../platform/observability/kube-prometheus-stack-values.yaml"),
    templatefile("${path.module}/../../../platform/observability/alertmanager-config.yaml.tpl", {
      slack_webhook_url = var.alertmanager_slack_webhook_url
    }),
  ]

  set {
    name  = "grafana.adminPassword"
    value = var.grafana_admin_password
  }
}

resource "helm_release" "tempo" {
  provider   = helm
  name       = "tempo"
  repository = "https://grafana.github.io/helm-charts"
  chart      = "tempo"
  namespace  = kubernetes_namespace.observability.metadata[0].name
  version    = "1.10.1"

  values = [file("${path.module}/../../../platform/observability/tempo-values.yaml")]
}

resource "helm_release" "otel_collector" {
  provider   = helm
  name       = "otel-collector"
  repository = "https://open-telemetry.github.io/opentelemetry-helm-charts"
  chart      = "opentelemetry-collector"
  namespace  = kubernetes_namespace.observability.metadata[0].name
  version    = "0.97.1"

  values     = [file("${path.module}/../../../platform/observability/otel-collector-values.yaml")]
  depends_on = [helm_release.tempo, helm_release.kube_prometheus_stack]
}

resource "kubectl_manifest" "slo_alerts" {
  provider   = kubectl
  yaml_body  = file("${path.module}/../../../platform/observability/slo-alerts.yaml")
  depends_on = [helm_release.kube_prometheus_stack]
}
