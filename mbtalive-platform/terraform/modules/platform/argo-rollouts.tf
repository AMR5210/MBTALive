# Argo Rollouts - the manual deployment gate. ArgoCD's
# syncPolicy.automated{selfHeal:true} (argocd/apps/*.yaml) rolls every push to
# main, including CI's auto-committed digest pins (.github/workflows/*-ci.yml),
# straight to 100% of a service's replicas with no pause or human checkpoint.
#
# Every service's k8s/deployment.yaml is a Rollout (argoproj.io/v1alpha1), not
# a plain Deployment - a near drop-in replacement (same spec.replicas/
# selector/template shape), using a basic canary strategy (no traffic-router
# plugin, no service mesh): a canary pod surges alongside the stable one(s),
# then an indefinite pause (`pause: {}`, no duration) holds until a human runs
# `kubectl argo rollouts promote <service>` or `abort`. That single mechanism
# is both "canary" and "manual approval", not metrics-gated automated
# analysis: these environments don't carry a representative production traffic
# pattern for an AnalysisTemplate to judge against, so a human checking
# Grafana/Tempo is the gate.
#
# ArgoCD needs no extra configuration to understand a Rollout's health - its
# own resource_customizations/argoproj.io/Rollout/health.lua ships embedded in
# the argocd binary, so sync status in the ArgoCD UI/CLI reflects Progressing/
# Paused/Healthy correctly out of the box.
#
# Installed cluster-wide (clusterInstall: true, the chart default) since it
# watches Rollouts across namespaces the way the ArgoCD controller does, in
# its own namespace rather than "mbtalive" - unlike KEDA (installed alongside
# the ScaledObjects it targets), closer to cert-manager/Envoy Gateway's shape:
# a cluster-scoped controller, not a namespace-scoped one.
resource "kubernetes_namespace" "argo_rollouts" {
  provider = kubernetes
  metadata {
    name = "argo-rollouts"
  }
}

resource "helm_release" "argo_rollouts" {
  provider   = helm
  name       = "argo-rollouts"
  repository = "https://argoproj.github.io/argo-helm"
  chart      = "argo-rollouts"
  namespace  = kubernetes_namespace.argo_rollouts.metadata[0].name
  version    = "2.41.1" # argo-rollouts app version v1.9.1
}
