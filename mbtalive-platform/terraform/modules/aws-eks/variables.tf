variable "cluster_name" {
  description = "Name of the Kubernetes cluster. Shared naming across substrates."
  type        = string
}

variable "region" {
  description = "AWS region to deploy into."
  type        = string
  default     = "us-east-1"
}

variable "kubernetes_version" {
  description = "Kubernetes control plane version."
  type        = string
  default     = "1.30"
}

variable "node_count" {
  description = "Desired number of worker nodes. Kept small - these environments are provisioned on demand and de-provisioned when idle to avoid standing cloud cost."
  type        = number
  default     = 3
}

variable "node_instance_type" {
  description = "EC2 instance type for worker nodes."
  type        = string
  default     = "t3.large"
}

variable "vpc_cidr" {
  description = "CIDR block for the cluster VPC."
  type        = string
  default     = "10.60.0.0/16"
}

variable "tags" {
  description = "Common resource tags."
  type        = map(string)
  default     = {}
}
