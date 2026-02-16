variable "cluster_name" {
  type    = string
  default = "mbtalive-aws"
}

variable "tier" {
  description = <<-EOT
    "dev" or "demo" - a cheap, fast-iterating sandbox to validate a Terraform
    change against real AWS (smaller node_count, smaller KEDA ceiling, no
    Postgres backup bucket/IRSA) vs. the full-size tier. Not traditional
    dev/staging/prod tiering - a smaller validation tier vs. a full-size tier.
    Pair with a distinct Terraform workspace (`terraform workspace new dev`)
    and your own `cluster_name` override to run both at once without
    resource-name collisions - variable defaults can't reference each other,
    so that pairing isn't automatic.
  EOT
  type        = string
  default     = "demo"
  validation {
    condition     = contains(["dev", "demo"], var.tier)
    error_message = "tier must be \"dev\" or \"demo\"."
  }
}

variable "region" {
  type    = string
  default = "us-east-1"
}

variable "node_count" {
  type    = number
  default = 3
}

variable "grafana_admin_password" {
  type      = string
  sensitive = true
}

variable "alertmanager_slack_webhook_url" {
  type      = string
  default   = ""
  sensitive = true
}

variable "vault_bootstrap_enabled" {
  description = "Set true only on the second apply of docs/vault-bootstrap.sh, after vault operator init has actually run. See modules/platform/variables.tf for the full explanation."
  type        = bool
  default     = false
}
