terraform {
  # >= 1.11.0, not this repo's usual 1.7.0 floor - the S3 backend below needs
  # use_lockfile (S3-native state locking via conditional writes), GA in
  # 1.11.0, which avoids the older DynamoDB-table locking pattern.
  required_version = ">= 1.11.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 2.13"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.31"
    }
    kubectl = {
      source  = "alekc/kubectl"
      version = "~> 2.0"
    }
    vault = {
      source  = "hashicorp/vault"
      version = "~> 5.0"
    }
  }

  # Empty (partial configuration) - bucket/key/region/use_lockfile are
  # supplied via `terraform init -backend-config=...`, not hardcoded here,
  # since this repo is cloned and run by more than one person and a committed
  # bucket name would only work for whoever created it first.
  # docs/bootstrap-state-backend.sh creates the bucket and prints the exact
  # init command to use. See "Terraform state backend" in docs/deployment.md
  # for the full reasoning, including why this bucket - unlike everything else
  # this platform provisions - is kept when an environment is de-provisioned.
  backend "s3" {}
}

provider "aws" {
  region = var.region
}

# Reaches Vault via the same kubectl port-forward docs/vault-bootstrap.sh
# sets up for the `vault operator init` step - Vault is ClusterIP-only (no
# LoadBalancer, same reasoning as everywhere else in this platform), and
# Terraform runs from the operator's own machine, not inside the cluster.
# Token comes from the VAULT_TOKEN environment variable, never a Terraform
# variable/state value - docs/vault-bootstrap.sh exports it right before
# the second-phase apply that actually needs it.
provider "vault" {
  address = "http://127.0.0.1:8200"
}

# Everything var.tier actually changes, in one place. "dev" ignores
# var.node_count entirely (a cheap sandbox doesn't need fine node-count
# control) - "demo" respects it, so the override works for anyone wanting a
# bigger/smaller full-size cluster.
# ingress_enabled is NOT tier-driven: it's an independent, explicit "is the
# Ingress capability needed right now" toggle (see
# modules/platform/variables.tf), not a dev-vs-demo distinction - forcing it
# via tier would conflate two orthogonal concerns.
locals {
  tier_defaults = {
    dev = {
      node_count               = 1
      keda_max_replicas        = 2
      postgres_backups_enabled = false
    }
    demo = {
      node_count               = var.node_count
      keda_max_replicas        = 5
      postgres_backups_enabled = true
    }
  }[var.tier]
}

module "substrate" {
  source = "../../modules/aws-eks"

  cluster_name = var.cluster_name
  region       = var.region
  node_count   = local.tier_defaults.node_count
  tags = {
    project   = "mbtalive-platform"
    substrate = "aws-eks"
    tier      = var.tier
  }
}

# Auth via `aws eks get-token` (IAM authenticator) - the only AWS-specific thing
# in this whole environment file. Everything downstream (module.platform) never
# sees it; it just gets a working Kubernetes/Helm/kubectl connection.
locals {
  exec_auth = {
    api_version = "client.authentication.k8s.io/v1beta1"
    command     = "aws"
    args        = ["eks", "get-token", "--cluster-name", module.substrate.cluster_name, "--region", var.region]
  }
}

provider "kubernetes" {
  host                   = module.substrate.cluster_endpoint
  cluster_ca_certificate = base64decode(module.substrate.cluster_ca_certificate)
  exec {
    api_version = local.exec_auth.api_version
    command     = local.exec_auth.command
    args        = local.exec_auth.args
  }
}

provider "helm" {
  kubernetes {
    host                   = module.substrate.cluster_endpoint
    cluster_ca_certificate = base64decode(module.substrate.cluster_ca_certificate)
    exec {
      api_version = local.exec_auth.api_version
      command     = local.exec_auth.command
      args        = local.exec_auth.args
    }
  }
}

provider "kubectl" {
  host                   = module.substrate.cluster_endpoint
  cluster_ca_certificate = base64decode(module.substrate.cluster_ca_certificate)
  load_config_file       = false
  exec {
    api_version = local.exec_auth.api_version
    command     = local.exec_auth.command
    args        = local.exec_auth.args
  }
}

# The gp3 StorageClass itself - the aws-ebs-csi-driver addon (enabled in
# modules/aws-eks) makes the driver available, but doesn't create this on its
# own. AWS-specific StorageClass parameters (volume type gp3) belong here,
# in the AWS environment root, not in the cloud-agnostic platform module.
resource "kubernetes_storage_class_v1" "gp3" {
  metadata {
    name = "gp3"
  }
  storage_provisioner    = "ebs.csi.aws.com"
  reclaim_policy         = "Delete"
  volume_binding_mode    = "WaitForFirstConsumer"
  allow_volume_expansion = true
  parameters = {
    type = "gp3"
  }

  depends_on = [module.substrate]
}

# Scoped to a model family by wildcard, not one hardcoded model ID -
# BEDROCK_MODEL_ID (services/llm-gateway/k8s/deployment.yaml) is meant to be
# swappable (a cheaper vs. higher-quality model) without also having to
# re-apply this policy every time. Foundation-model ARNs have no account-ID
# segment - they're region-scoped only, not account-scoped.
resource "aws_iam_policy" "llm_gateway_bedrock_invoke" {
  name        = "${var.cluster_name}-llm-gateway-bedrock-invoke"
  description = "Least-privilege InvokeModel access for the llm-gateway pod, scoped to Amazon Nova models (foundation models + US cross-region inference profiles)."

  # Nova is invoked via a cross-region inference profile (us.amazon.nova-*),
  # which needs InvokeModel on both the profile ARN and the underlying
  # foundation-model ARNs in every region the profile can route to - hence the
  # wildcard region on the foundation-model resource. Swap these for
  # anthropic.* if the account's AWS Marketplace subscription for Anthropic
  # models is ever completed.
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "InvokeNovaModels"
        Effect = "Allow"
        Action = ["bedrock:InvokeModel"]
        Resource = [
          "arn:aws:bedrock:*::foundation-model/amazon.nova-*",
          "arn:aws:bedrock:*:*:inference-profile/us.amazon.nova-*",
        ]
      }
    ]
  })
}

# IRSA role for the llm-gateway ServiceAccount (created by
# terraform/modules/platform/llm-gateway.tf, not here) - lives in this
# AWS-specific environment root rather than modules/aws-eks because this is
# one particular application's access to one particular external AWS
# service, not a generic cluster capability every deployment of this
# substrate module would need (contrast with the EBS CSI driver role in
# modules/aws-eks, which every workload needing persistent storage depends
# on regardless of which app it is).
module "llm_gateway_bedrock_irsa" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts-eks"
  version = "~> 5.0"

  role_name = "${var.cluster_name}-llm-gateway-bedrock"

  role_policy_arns = {
    bedrock_invoke = aws_iam_policy.llm_gateway_bedrock_invoke.arn
  }

  oidc_providers = {
    main = {
      provider_arn               = module.substrate.oidc_provider_arn
      namespace_service_accounts = ["mbtalive:llm-gateway"]
    }
  }

  tags = {
    project = "mbtalive-platform"
  }
}

# commute-notifier's Bedrock access - identical shape to the llm-gateway
# policy/role above (same Nova scoping, same IRSA module), just a second
# ServiceAccount. Kept as its own policy/role rather than shared so the two
# services' Bedrock access can be revoked or scoped independently.
resource "aws_iam_policy" "commute_notifier_bedrock_invoke" {
  name        = "${var.cluster_name}-commute-notifier-bedrock-invoke"
  description = "Least-privilege InvokeModel access for the commute-notifier pod, scoped to Amazon Nova models (foundation models + US cross-region inference profiles)."

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "InvokeNovaModels"
        Effect = "Allow"
        Action = ["bedrock:InvokeModel"]
        Resource = [
          "arn:aws:bedrock:*::foundation-model/amazon.nova-*",
          "arn:aws:bedrock:*:*:inference-profile/us.amazon.nova-*",
        ]
      }
    ]
  })
}

module "commute_notifier_bedrock_irsa" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts-eks"
  version = "~> 5.0"

  role_name = "${var.cluster_name}-commute-notifier-bedrock"

  role_policy_arns = {
    bedrock_invoke = aws_iam_policy.commute_notifier_bedrock_invoke.arn
  }

  oidc_providers = {
    main = {
      provider_arn               = module.substrate.oidc_provider_arn
      namespace_service_accounts = ["mbtalive:commute-notifier"]
    }
  }

  tags = {
    project = "mbtalive-platform"
  }
}

# Vault's auto-unseal key. deletion_window_in_days is set to AWS's minimum
# (7, not the 30-day default) - a scheduled-for-deletion KMS key can't be
# force-destroyed, so this is the one resource in this whole platform that
# can outlive `terraform destroy` for a stretch afterward. Worth knowing
# before assuming teardown is instantaneous (see docs/teardown.sh).
resource "aws_kms_key" "vault_unseal" {
  description             = "${var.cluster_name} Vault auto-unseal key"
  deletion_window_in_days = 7
  enable_key_rotation     = true
}

resource "aws_kms_alias" "vault_unseal" {
  name          = "alias/${var.cluster_name}-vault-unseal"
  target_key_id = aws_kms_key.vault_unseal.key_id
}

resource "aws_iam_policy" "vault_kms_unseal" {
  name        = "${var.cluster_name}-vault-kms-unseal"
  description = "Least-privilege access for Vault's awskms auto-unseal - one key, three actions."

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "VaultAutoUnseal"
        Effect   = "Allow"
        Action   = ["kms:Encrypt", "kms:Decrypt", "kms:DescribeKey"]
        Resource = aws_kms_key.vault_unseal.arn
      }
    ]
  })
}

module "vault_kms_irsa" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts-eks"
  version = "~> 5.0"

  role_name = "${var.cluster_name}-vault-kms-unseal"

  role_policy_arns = {
    kms_unseal = aws_iam_policy.vault_kms_unseal.arn
  }

  oidc_providers = {
    main = {
      provider_arn               = module.substrate.oidc_provider_arn
      namespace_service_accounts = ["vault:vault"]
    }
  }

  tags = {
    project = "mbtalive-platform"
  }
}

# The one cloud-specific piece of the whole Vault setup - see
# modules/platform/variables.tf's vault_seal_hcl description. Everything
# else (secrets engines, policies, the Kubernetes auth method, ESO) is
# identical to environments/gke's.
locals {
  vault_seal_hcl = <<-EOT
    seal "awskms" {
      region     = "${var.region}"
      kms_key_id = "${aws_kms_key.vault_unseal.key_id}"
    }
  EOT
}

# Postgres backup destination. No bootstrap ceremony needed here (unlike
# Vault) - the bucket and IRSA role are ordinary Terraform resources, ready
# the moment this apply finishes.
#
# count-gated on local.tier_defaults.postgres_backups_enabled - "dev" tier
# skips this bucket/IAM entirely (see the tier_defaults comment above
# module.substrate): one less real cost, one less thing to wait on, for a
# sandbox whose whole point is a cheap, fast Terraform-change check, not a
# full-size stand-up.
#
# force_destroy = true is a tradeoff: without it, `terraform destroy` fails
# outright on a non-empty bucket, breaking the provision/de-provision workflow
# this platform relies on for cost control. The cost is that backup history
# doesn't survive teardown either - this bucket protects against a Postgres pod
# dying *during* an environment's lifetime, not across teardowns. A deployment
# that needs backups to outlive the cluster would manage this bucket in
# separate, longer-lived Terraform state - not built here.
resource "aws_s3_bucket" "postgres_backups" {
  count = local.tier_defaults.postgres_backups_enabled ? 1 : 0

  bucket        = "${var.cluster_name}-pg-backups"
  force_destroy = true
}

resource "aws_s3_bucket_public_access_block" "postgres_backups" {
  count = local.tier_defaults.postgres_backups_enabled ? 1 : 0

  bucket                  = aws_s3_bucket.postgres_backups[0].id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_iam_policy" "postgres_backups" {
  count = local.tier_defaults.postgres_backups_enabled ? 1 : 0

  name        = "${var.cluster_name}-postgres-backups"
  description = "Least-privilege access for the Barman Cloud Plugin sidecar to read/write Postgres backups - one bucket, no more."

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "ListBucket"
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = aws_s3_bucket.postgres_backups[0].arn
      },
      {
        Sid      = "ReadWriteObjects"
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
        Resource = "${aws_s3_bucket.postgres_backups[0].arn}/*"
      }
    ]
  })
}

# Bound to mbtalive:mbtalive-db - CloudNativePG auto-creates a ServiceAccount
# matching the Cluster resource's own name (see
# platform/datastores/postgres-cluster.yaml.tpl's metadata.name), annotated
# via that Cluster's serviceAccountTemplate rather than a separately
# Terraform-managed ServiceAccount resource - same IRSA mechanism as
# llm-gateway/Vault, applied to a different pod's identity.
module "postgres_backups_irsa" {
  count = local.tier_defaults.postgres_backups_enabled ? 1 : 0

  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts-eks"
  version = "~> 5.0"

  role_name = "${var.cluster_name}-postgres-backups"

  role_policy_arns = {
    postgres_backups = aws_iam_policy.postgres_backups[0].arn
  }

  oidc_providers = {
    main = {
      provider_arn               = module.substrate.oidc_provider_arn
      namespace_service_accounts = ["mbtalive:mbtalive-db"]
    }
  }

  tags = {
    project = "mbtalive-platform"
  }
}

module "platform" {
  source = "../../modules/platform"
  providers = {
    helm       = helm
    kubernetes = kubernetes
    kubectl    = kubectl
    vault      = vault
  }

  storage_class                  = "gp3"
  grafana_admin_password         = var.grafana_admin_password
  alertmanager_slack_webhook_url = var.alertmanager_slack_webhook_url
  keda_max_replicas              = local.tier_defaults.keda_max_replicas

  vault_seal_hcl          = local.vault_seal_hcl
  vault_bootstrap_enabled = var.vault_bootstrap_enabled
  vault_service_account_annotations = {
    "eks.amazonaws.com/role-arn" = module.vault_kms_irsa.iam_role_arn
  }

  llm_gateway_service_account_annotations = {
    "eks.amazonaws.com/role-arn" = module.llm_gateway_bedrock_irsa.iam_role_arn
  }

  commute_notifier_service_account_annotations = {
    "eks.amazonaws.com/role-arn" = module.commute_notifier_bedrock_irsa.iam_role_arn
  }

  postgres_backup_destination_path = local.tier_defaults.postgres_backups_enabled ? "s3://${aws_s3_bucket.postgres_backups[0].bucket}/postgres" : ""
  postgres_backup_provider         = local.tier_defaults.postgres_backups_enabled ? "s3" : ""
  postgres_service_account_annotations = local.tier_defaults.postgres_backups_enabled ? {
    "eks.amazonaws.com/role-arn" = module.postgres_backups_irsa[0].iam_role_arn
  } : {}

  depends_on = [module.substrate, kubernetes_storage_class_v1.gp3]
}
