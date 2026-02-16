# The commute-notifier ServiceAccount, same rationale as llm-gateway.tf: its
# existence is cloud-agnostic (the Rollout in
# services/commute-notifier/k8s/deployment.yaml references it by name on every
# substrate), but its cloud-identity annotation (an IRSA role ARN for Bedrock)
# is AWS-account-specific and doesn't exist until the IAM role is applied - so
# Terraform owns this one resource while ArgoCD owns the Rollout/ConfigMap that
# reference it by name.
resource "kubernetes_service_account_v1" "commute_notifier" {
  provider = kubernetes
  metadata {
    name        = "commute-notifier"
    namespace   = kubernetes_namespace.mbtalive.metadata[0].name
    annotations = var.commute_notifier_service_account_annotations
  }
}
