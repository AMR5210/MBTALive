# AWS-specific substrate. This is the ONLY module in the platform that should contain
# an "aws_*" resource or reference the AWS provider. Everything above the cluster
# (Kafka, observability, data stores, app services) lives in the platform layer and
# talks to Kubernetes only, so it is identical regardless of which substrate module
# stood the cluster up.

data "aws_availability_zones" "available" {
  state = "available"
}

locals {
  azs = slice(data.aws_availability_zones.available.names, 0, 3)
}

module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "~> 5.0"

  name = "${var.cluster_name}-vpc"
  cidr = var.vpc_cidr

  azs             = local.azs
  private_subnets = [for i in range(length(local.azs)) : cidrsubnet(var.vpc_cidr, 4, i)]
  public_subnets  = [for i in range(length(local.azs)) : cidrsubnet(var.vpc_cidr, 4, i + 8)]

  enable_nat_gateway   = true
  single_nat_gateway   = true # one NAT gateway is enough for a cost-optimized, ephemeral environment
  enable_dns_hostnames = true

  public_subnet_tags = {
    "kubernetes.io/role/elb"                    = "1"
    "kubernetes.io/cluster/${var.cluster_name}" = "shared"
  }
  private_subnet_tags = {
    "kubernetes.io/role/internal-elb"           = "1"
    "kubernetes.io/cluster/${var.cluster_name}" = "shared"
  }

  tags = var.tags
}

module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "~> 20.0"

  cluster_name    = var.cluster_name
  cluster_version = var.kubernetes_version

  vpc_id     = module.vpc.vpc_id
  subnet_ids = module.vpc.private_subnets

  cluster_endpoint_public_access = true

  # IRSA (IAM Roles for Service Accounts) - lets the llm-gateway pod assume an IAM
  # role scoped to bedrock:InvokeModel without static credentials in the container.
  enable_irsa = true

  # A fresh EKS cluster ships an in-tree "gp2" default StorageClass, but no
  # "gp3" of any kind - the platform layer's Postgres/Kafka/MinIO PVCs
  # (storage_class = "gp3", set in environments/aws/main.tf) would sit
  # Pending forever without this addon. The actual "gp3" StorageClass object
  # is created in environments/aws/main.tf via the kubernetes provider, once
  # this addon has made the driver available for it to reference.
  cluster_addons = {
    coredns    = {}
    kube-proxy = {}
    # The default AWS VPC CNI ignores NetworkPolicy resources entirely - the
    # policies in modules/platform/network-policies.tf would be silently
    # inert without this. enableNetworkPolicy turns on the VPC CNI's native
    # policy engine (ships as part of the addon since v1.14+, no separate
    # Calico install needed).
    vpc-cni = {
      configuration_values = jsonencode({
        enableNetworkPolicy = "true"
      })
    }
    aws-ebs-csi-driver = {
      service_account_role_arn = module.ebs_csi_irsa.iam_role_arn
    }
  }

  eks_managed_node_groups = {
    default = {
      instance_types = [var.node_instance_type]
      min_size       = 1
      max_size       = var.node_count + 2
      desired_size   = var.node_count
    }
  }

  tags = var.tags
}

module "ebs_csi_irsa" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts-eks"
  version = "~> 5.0"

  role_name             = "${var.cluster_name}-ebs-csi-driver"
  attach_ebs_csi_policy = true

  oidc_providers = {
    main = {
      provider_arn               = module.eks.oidc_provider_arn
      namespace_service_accounts = ["kube-system:ebs-csi-controller-sa"]
    }
  }

  tags = var.tags
}
