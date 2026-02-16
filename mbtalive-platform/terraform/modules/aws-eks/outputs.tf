output "cluster_name" {
  description = "Name of the EKS cluster (common substrate interface)."
  value       = module.eks.cluster_name
}

output "cluster_endpoint" {
  description = "Kubernetes API server endpoint (common substrate interface)."
  value       = module.eks.cluster_endpoint
}

output "cluster_ca_certificate" {
  description = "Base64-encoded cluster CA certificate (common substrate interface)."
  value       = module.eks.cluster_certificate_authority_data
}

output "oidc_provider_arn" {
  description = "OIDC provider ARN for IRSA - used to grant the llm-gateway pod scoped Bedrock access."
  value       = module.eks.oidc_provider_arn
}

output "kubeconfig_command" {
  description = "Command to fetch a local kubeconfig for this cluster."
  value       = "aws eks update-kubeconfig --name ${module.eks.cluster_name} --region ${var.region}"
}
