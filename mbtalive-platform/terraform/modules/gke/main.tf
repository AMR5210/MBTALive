# GCP-specific substrate. This is the ONLY module in the platform that should contain
# a "google_*" resource or reference the Google provider. It exposes the same
# cluster_name / node_count in, cluster_endpoint / cluster_ca_certificate out
# interface as modules/aws-eks so the platform layer above it never has to know
# which cloud it's running on.

resource "google_compute_network" "vpc" {
  name                    = "${var.cluster_name}-vpc"
  auto_create_subnetworks = false
}

resource "google_compute_subnetwork" "subnet" {
  name          = "${var.cluster_name}-subnet"
  network       = google_compute_network.vpc.id
  ip_cidr_range = var.vpc_cidr
  region        = var.region

  secondary_ip_range {
    range_name    = "pods"
    ip_cidr_range = cidrsubnet(var.vpc_cidr, 4, 1)
  }
  secondary_ip_range {
    range_name    = "services"
    ip_cidr_range = cidrsubnet(var.vpc_cidr, 8, 32)
  }
}

resource "google_container_cluster" "this" {
  name     = var.cluster_name
  project  = var.project_id
  location = var.region

  network    = google_compute_network.vpc.id
  subnetwork = google_compute_subnetwork.subnet.id

  # Node pool is managed as a separate resource below, matching the pattern used
  # by the EKS managed node group in modules/aws-eks.
  remove_default_node_pool = true
  initial_node_count       = 1

  # Unlike EKS, no separate CSI driver addon/IRSA-equivalent role is added
  # here: GKE's Compute Engine persistent disk CSI driver ships enabled by
  # default on the REGULAR release channel and provisions a ready-to-use
  # "standard-rwo" StorageClass out of the box. Worth a
  # `kubectl get storageclass` double-check on first real apply (see
  # docs/deployment.md); compare against modules/aws-eks/main.tf, where the AWS
  # equivalent ("gp3") needs its own addon + StorageClass.

  release_channel {
    channel = "REGULAR"
  }

  # Dataplane V2 (Cilium-based) is GKE's current recommended networking mode
  # and enables NetworkPolicy enforcement natively - without it, the policies
  # in modules/platform/network-policies.tf would be accepted by the API server
  # but never actually enforced, same class of gap as EKS's default VPC CNI
  # (see modules/aws-eks/main.tf). Explicit here rather than relying on the
  # provider/API default for a given cluster version/region.
  datapath_provider = "ADVANCED_DATAPATH"

  ip_allocation_policy {
    cluster_secondary_range_name  = "pods"
    services_secondary_range_name = "services"
  }

  workload_identity_config {
    workload_pool = "${var.project_id}.svc.id.goog"
  }

  deletion_protection = false # environments here are ephemeral by choice - provisioned on demand, de-provisioned when idle
}

resource "google_container_node_pool" "default" {
  name     = "${var.cluster_name}-default-pool"
  project  = var.project_id
  location = var.region
  cluster  = google_container_cluster.this.name

  node_count = var.node_count

  node_config {
    machine_type = var.node_machine_type
    labels       = var.labels

    workload_metadata_config {
      mode = "GKE_METADATA" # Workload Identity - mirrors IRSA on the AWS side
    }

    oauth_scopes = [
      "https://www.googleapis.com/auth/cloud-platform",
    ]
  }

  autoscaling {
    min_node_count = 1
    max_node_count = var.node_count + 2
  }
}
