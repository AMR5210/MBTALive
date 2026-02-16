# The llm-gateway ServiceAccount's own existence is cloud-agnostic (every
# substrate needs one, matching the Deployment's serviceAccountName in
# services/llm-gateway/k8s/deployment.yaml), but its cloud-identity
# annotation is not - hence living here as a Terraform-managed resource
# rather than in the static, ArgoCD-synced k8s manifests. A role ARN is
# AWS-account-specific and doesn't exist until *after* the IAM role that
# creates it is applied, so it can't be committed as a static YAML value the
# way the rest of the app's Kubernetes manifests are. Terraform owns this one
# resource; ArgoCD still owns the Deployment/ConfigMap/Service that reference
# it by name - no double-management of the same object.
resource "kubernetes_service_account_v1" "llm_gateway" {
  provider = kubernetes
  metadata {
    name        = "llm-gateway"
    namespace   = kubernetes_namespace.mbtalive.metadata[0].name
    annotations = var.llm_gateway_service_account_annotations
  }
}
