output "kubeconfig_command" {
  value = module.substrate.kubeconfig_command
}

output "kafka_bootstrap_servers" {
  value = module.platform.kafka_bootstrap_servers
}

output "grafana_service" {
  value = module.platform.grafana_service
}
