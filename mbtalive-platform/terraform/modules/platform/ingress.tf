# Optional real Ingress + automated TLS - entirely off by default
# (var.ingress_enabled = false), so a normal `terraform apply` costs nothing
# extra and behaves exactly as it does everywhere else in this platform:
# ClusterIP + `kubectl port-forward`. Flip ingress_enabled = true only when
# a public entry point is actually needed - that's what creates the cloud
# LoadBalancer this depends on, a real, billed resource the moment it
# exists, which doesn't belong in a normal apply while an environment's
# cloud resources are kept minimal for cost control.
#
# Envoy Gateway (Gateway API), not ingress-nginx: the Kubernetes Ingress NGINX
# Controller was retired by SIG Network and the Security Response Committee on
# 2026-03-24 - no further releases, bugfixes, or CVE fixes. Gateway API is the
# maintained successor to Ingress, and Envoy Gateway (CNCF, self-hosted,
# cloud-agnostic) is the implementation - same "self-host it, don't lean on a
# cloud-managed equivalent" reasoning as Strimzi and kube-prometheus-stack
# elsewhere, and a better fit than AWS Load Balancer Controller / GKE's native
# Ingress-GCE: one cloud-agnostic controller, not two substrate-specific ones.
#
# Envoy Gateway's own control-plane Service is `type: LoadBalancer` by
# default (the chart's own default, unchanged here) - that's the only
# cloud-specific thing about any of this, and it needs no cloud-specific
# Terraform: both EKS's and GKE's cloud-controller-manager provision a real
# load balancer (NLB / GCLB respectively) automatically.
#
# TLS is self-signed (cert-manager's SelfSigned ClusterIssuer via its
# Gateway API "gateway-shim" support), not Let's Encrypt: ACME's
# HTTP-01/DNS-01 challenges need a real domain pointed at the LoadBalancer's
# IP, which var.ingress_hostname's default isn't. Real TLS is a
# ClusterIssuer swap away once a domain exists - the Gateway/HTTPRoute
# resources below reference it only by name and don't change.
#
# cert-manager itself lives in cert-manager.tf - an unconditional dependency
# shared with backups.tf's Barman Cloud Plugin.

resource "kubernetes_namespace" "envoy_gateway" {
  count    = var.ingress_enabled ? 1 : 0
  provider = kubernetes
  metadata {
    name = "envoy-gateway-system"
  }
}

# Installs both the Gateway API CRDs and Envoy Gateway's own CRDs by default
# (crds.enabled below). Worth a real-cluster check on GKE before relying on
# this: GKE ships its own Gateway API CRD management for its native GKE Gateway
# controller, which could conflict on version - see modules/gke/main.tf's
# StorageClass comment for the same cross-substrate caveat.
resource "helm_release" "envoy_gateway" {
  count      = var.ingress_enabled ? 1 : 0
  provider   = helm
  name       = "envoy-gateway"
  repository = "oci://docker.io/envoyproxy"
  chart      = "gateway-helm"
  namespace  = kubernetes_namespace.envoy_gateway[0].metadata[0].name
  version    = "1.8.3"

  set {
    name  = "crds.enabled"
    value = "true"
  }
}

# SelfSigned needs no external validation (no ACME account, no DNS) - the
# simplest correct issuer for a domain-free setup. Swap this one resource for
# an ACME ClusterIssuer (Let's Encrypt) if a real domain ever gets pointed
# at Envoy Gateway's LoadBalancer IP; the Gateway resource below doesn't
# have to change, since it references this issuer only by name.
resource "kubectl_manifest" "selfsigned_cluster_issuer" {
  count    = var.ingress_enabled ? 1 : 0
  provider = kubectl
  yaml_body = yamlencode({
    apiVersion = "cert-manager.io/v1"
    kind       = "ClusterIssuer"
    metadata   = { name = "selfsigned" }
    spec       = { selfSigned = {} }
  })
  depends_on = [helm_release.cert_manager]
}

resource "kubectl_manifest" "gateway_class" {
  count    = var.ingress_enabled ? 1 : 0
  provider = kubectl
  yaml_body = yamlencode({
    apiVersion = "gateway.networking.k8s.io/v1"
    kind       = "GatewayClass"
    metadata   = { name = "envoy-gateway" }
    spec       = { controllerName = "gateway.envoyproxy.io/gatewayclass-controller" }
  })
  depends_on = [helm_release.envoy_gateway]
}

# One Gateway, one TLS listener per service multiplexed by SNI on port 443 -
# each service keeps its own hostname and its own cert-manager-issued
# certificate. sectionName on each HTTPRoute below ties it to the specific
# listener it belongs to, so insights-api's route can't accidentally attach to
# account-service's listener or vice versa.
resource "kubectl_manifest" "gateway" {
  count    = var.ingress_enabled ? 1 : 0
  provider = kubectl
  yaml_body = yamlencode({
    apiVersion = "gateway.networking.k8s.io/v1"
    kind       = "Gateway"
    metadata = {
      name      = "mbtalive-gateway"
      namespace = kubernetes_namespace.mbtalive.metadata[0].name
      annotations = {
        "cert-manager.io/cluster-issuer" = "selfsigned"
      }
    }
    spec = {
      gatewayClassName = "envoy-gateway"
      listeners = [
        {
          name     = "insights-api"
          protocol = "HTTPS"
          port     = 443
          hostname = "insights.${var.ingress_hostname}"
          tls = {
            mode            = "Terminate"
            certificateRefs = [{ name = "insights-api-tls" }]
          }
          allowedRoutes = { namespaces = { from = "Same" } }
        },
        {
          name     = "account-service"
          protocol = "HTTPS"
          port     = 443
          hostname = "account.${var.ingress_hostname}"
          tls = {
            mode            = "Terminate"
            certificateRefs = [{ name = "account-service-tls" }]
          }
          allowedRoutes = { namespaces = { from = "Same" } }
        },
        {
          name     = "transit-api"
          protocol = "HTTPS"
          port     = 443
          hostname = "transit.${var.ingress_hostname}"
          tls = {
            mode            = "Terminate"
            certificateRefs = [{ name = "transit-api-tls" }]
          }
          allowedRoutes = { namespaces = { from = "Same" } }
        },
      ]
    }
  })
  depends_on = [kubectl_manifest.gateway_class, kubectl_manifest.selfsigned_cluster_issuer]
}

resource "kubectl_manifest" "insights_api_route" {
  count    = var.ingress_enabled ? 1 : 0
  provider = kubectl
  yaml_body = yamlencode({
    apiVersion = "gateway.networking.k8s.io/v1"
    kind       = "HTTPRoute"
    metadata = {
      name      = "insights-api"
      namespace = kubernetes_namespace.mbtalive.metadata[0].name
    }
    spec = {
      parentRefs = [{ name = "mbtalive-gateway", sectionName = "insights-api" }]
      hostnames  = ["insights.${var.ingress_hostname}"]
      rules = [{
        backendRefs = [{ name = "insights-api", port = 8080 }]
      }]
    }
  })
  depends_on = [kubectl_manifest.gateway]
}

resource "kubectl_manifest" "account_service_route" {
  count    = var.ingress_enabled ? 1 : 0
  provider = kubectl
  yaml_body = yamlencode({
    apiVersion = "gateway.networking.k8s.io/v1"
    kind       = "HTTPRoute"
    metadata = {
      name      = "account-service"
      namespace = kubernetes_namespace.mbtalive.metadata[0].name
    }
    spec = {
      parentRefs = [{ name = "mbtalive-gateway", sectionName = "account-service" }]
      hostnames  = ["account.${var.ingress_hostname}"]
      rules = [{
        backendRefs = [{ name = "account-service", port = 8080 }]
      }]
    }
  })
  depends_on = [kubectl_manifest.gateway]
}

# transit-api's /v1/predictions/stream is a long-lived SSE connection. Envoy's
# default HTTP stream idle timeout would cut it; a BackendTrafficPolicy raising
# the timeout for this route is the follow-up if streams get dropped in-cluster
# (the app already reconnects with backoff, so it degrades gracefully without
# one). Plain request/response endpoints need nothing extra.
resource "kubectl_manifest" "transit_api_route" {
  count    = var.ingress_enabled ? 1 : 0
  provider = kubectl
  yaml_body = yamlencode({
    apiVersion = "gateway.networking.k8s.io/v1"
    kind       = "HTTPRoute"
    metadata = {
      name      = "transit-api"
      namespace = kubernetes_namespace.mbtalive.metadata[0].name
    }
    spec = {
      parentRefs = [{ name = "mbtalive-gateway", sectionName = "transit-api" }]
      hostnames  = ["transit.${var.ingress_hostname}"]
      rules = [{
        backendRefs = [{ name = "transit-api", port = 8080 }]
      }]
    }
  })
  depends_on = [kubectl_manifest.gateway]
}
