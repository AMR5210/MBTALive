# cert-manager - unconditional, unlike ingress.tf's Envoy Gateway. Two
# features need it: the optional Ingress (var.ingress_enabled), and
# backups.tf's Barman Cloud Plugin, whose install bundle provisions its own
# cert-manager Issuer/Certificate pair (mTLS between the CNPG operator and the
# plugin's sidecar) that bootstraps only if cert-manager is already running,
# regardless of var.ingress_enabled. In its own file as a shared dependency of
# both.
resource "kubernetes_namespace" "cert_manager" {
  provider = kubernetes
  metadata {
    name = "cert-manager"
  }
}

resource "helm_release" "cert_manager" {
  provider   = helm
  name       = "cert-manager"
  repository = "https://charts.jetstack.io"
  chart      = "cert-manager"
  namespace  = kubernetes_namespace.cert_manager.metadata[0].name
  version    = "v1.16.2"

  set {
    name  = "crds.enabled"
    value = "true"
  }

  # cert-manager's Gateway API support ("gateway-shim") is still behind a
  # feature gate as of v1.16 - without this, ingress.tf's Gateway resource
  # (when var.ingress_enabled = true) would have its
  # cert-manager.io/cluster-issuer annotation silently ignored instead of
  # provisioning a Certificate. Harmless to always set whether or not Ingress
  # is on.
  set {
    name  = "featureGates"
    value = "ExperimentalGatewayAPISupport=true"
  }
}
