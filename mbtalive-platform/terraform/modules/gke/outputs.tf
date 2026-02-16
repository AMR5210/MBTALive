output "cluster_name" {
  description = "Name of the GKE cluster (common substrate interface)."
  value       = google_container_cluster.this.name
}

output "cluster_endpoint" {
  description = "Kubernetes API server endpoint (common substrate interface)."
  value       = "https://${google_container_cluster.this.endpoint}"
}

output "cluster_ca_certificate" {
  description = "Base64-encoded cluster CA certificate (common substrate interface)."
  value       = google_container_cluster.this.master_auth[0].cluster_ca_certificate
}

output "workload_identity_pool" {
  description = "Workload Identity pool - GCP's equivalent of the AWS OIDC/IRSA mechanism."
  value       = google_container_cluster.this.workload_identity_config[0].workload_pool
}

output "kubeconfig_command" {
  description = "Command to fetch a local kubeconfig for this cluster."
  value       = "gcloud container clusters get-credentials ${google_container_cluster.this.name} --region ${var.region} --project ${var.project_id}"
}
