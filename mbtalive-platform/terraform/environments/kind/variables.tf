variable "grafana_admin_password" {
  type      = string
  sensitive = true
  default   = "dev-only-not-secret"
}

variable "alertmanager_slack_webhook_url" {
  type      = string
  default   = ""
  sensitive = true
}

variable "vault_bootstrap_enabled" {
  description = "Set true only on the second apply of docs/vault-bootstrap.sh, after vault operator init/unseal has actually run. See modules/platform/variables.tf for the full explanation."
  type        = bool
  default     = false
}
