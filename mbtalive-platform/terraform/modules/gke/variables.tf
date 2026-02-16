variable "cluster_name" {
  description = "Name of the Kubernetes cluster. Shared naming across substrates."
  type        = string
}

variable "project_id" {
  description = "GCP project ID."
  type        = string
}

variable "region" {
  description = "GCP region to deploy into."
  type        = string
  default     = "us-east1"
}

variable "kubernetes_version" {
  description = "GKE release channel version prefix. Left flexible - GKE manages patch versions via the release channel."
  type        = string
  default     = "1.30"
}

variable "node_count" {
  description = "Desired number of worker nodes. Mirrors modules/aws-eks so both substrates are directly comparable."
  type        = number
  default     = 3
}

variable "node_machine_type" {
  description = "GCE machine type for worker nodes."
  type        = string
  default     = "e2-standard-4"
}

variable "vpc_cidr" {
  description = "CIDR block for the cluster VPC subnet."
  type        = string
  default     = "10.70.0.0/16"
}

variable "labels" {
  description = "Common resource labels (GCP's equivalent of AWS tags)."
  type        = map(string)
  default     = {}
}
