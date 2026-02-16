#!/usr/bin/env bash
# One-time (per AWS account / GCP project) setup for the Terraform state
# backend. The bucket lives outside the environments/aws|gke Terraform state
# it holds — state needs somewhere to live before Terraform can manage
# anything — so it's bootstrapped by this script rather than by Terraform.
# Idempotent; safe to re-run. See "Terraform state backend" in
# docs/deployment.md for detail.
#
# Usage: docs/bootstrap-state-backend.sh <aws|gke> [gcp-project-id]
set -euo pipefail

SUBSTRATE="${1:-}"
if [[ "$SUBSTRATE" != "aws" && "$SUBSTRATE" != "gke" ]]; then
  echo "Usage: $0 <aws|gke> [gcp-project-id]" >&2
  exit 1
fi

if [[ "$SUBSTRATE" == "aws" ]]; then
  REGION="${AWS_REGION:-us-east-1}"
  ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"
  # Account-ID-suffixed: S3 bucket names are globally unique across all AWS
  # accounts, so a plain "mbtalive-platform-tfstate" could collide. The
  # account ID makes it unique with no user input.
  BUCKET="mbtalive-platform-tfstate-${ACCOUNT_ID}"

  if aws s3api head-bucket --bucket "${BUCKET}" 2>/dev/null; then
    echo "==> ${BUCKET} already exists - skipping create, still confirming versioning/encryption/public-access settings."
  else
    echo "==> Creating s3://${BUCKET} in ${REGION}"
    if [[ "${REGION}" == "us-east-1" ]]; then
      # us-east-1 is the one region create-bucket rejects a
      # LocationConstraint for - a real API inconsistency, not a typo.
      aws s3api create-bucket --bucket "${BUCKET}" --region "${REGION}"
    else
      aws s3api create-bucket --bucket "${BUCKET}" --region "${REGION}" \
        --create-bucket-configuration LocationConstraint="${REGION}"
    fi
  fi

  echo "==> Enabling versioning (recovers a previous state file if one is ever overwritten badly)"
  aws s3api put-bucket-versioning --bucket "${BUCKET}" --versioning-configuration Status=Enabled

  echo "==> Blocking all public access"
  aws s3api put-public-access-block --bucket "${BUCKET}" --public-access-block-configuration \
    BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true

  echo "==> Enabling default server-side encryption"
  aws s3api put-bucket-encryption --bucket "${BUCKET}" --server-side-encryption-configuration \
    '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"}}]}'

  echo ""
  echo "==> Done. Initialize the AWS environment with (one-time - .terraform/"
  echo "    caches this afterward, so a plain \`terraform init\` is enough on"
  echo "    every run after this one):"
  echo ""
  echo "    cd mbtalive-platform/terraform/environments/aws"
  echo "    terraform init \\"
  echo "      -backend-config=\"bucket=${BUCKET}\" \\"
  echo "      -backend-config=\"key=terraform.tfstate\" \\"
  echo "      -backend-config=\"region=${REGION}\" \\"
  echo "      -backend-config=\"use_lockfile=true\""
  echo ""
  echo "    If you already have local state from a previous apply, add"
  echo "    -migrate-state to that command to move it into this bucket"
  echo "    instead of starting fresh."

else # gke
  PROJECT_ID="${2:-${TF_VAR_project_id:-}}"
  if [[ -z "${PROJECT_ID}" ]]; then
    echo "Usage: $0 gke <gcp-project-id>   (or export TF_VAR_project_id)" >&2
    exit 1
  fi
  # Project-ID-prefixed for the same reason the S3 bucket is account-ID-
  # suffixed - GCS bucket names are also global, and the project ID is
  # already guaranteed unique to you.
  BUCKET="${PROJECT_ID}-mbtalive-platform-tfstate"

  if gcloud storage buckets describe "gs://${BUCKET}" >/dev/null 2>&1; then
    echo "==> gs://${BUCKET} already exists - skipping create, still confirming versioning."
  else
    echo "==> Creating gs://${BUCKET}"
    gcloud storage buckets create "gs://${BUCKET}" \
      --project "${PROJECT_ID}" \
      --uniform-bucket-level-access \
      --public-access-prevention
  fi

  echo "==> Enabling versioning (recovers a previous state file if one is ever overwritten badly)"
  gcloud storage buckets update "gs://${BUCKET}" --versioning

  echo ""
  echo "==> Done. Initialize the GKE environment with (one-time - .terraform/"
  echo "    caches this afterward, so a plain \`terraform init\` is enough on"
  echo "    every run after this one):"
  echo ""
  echo "    cd mbtalive-platform/terraform/environments/gke"
  echo "    terraform init \\"
  echo "      -backend-config=\"bucket=${BUCKET}\" \\"
  echo "      -backend-config=\"prefix=terraform/state\""
  echo ""
  echo "    GCS's backend needs no separate locking flag or table, unlike"
  echo "    S3 - it uses the state object's own generation number as a lock."
  echo ""
  echo "    If you already have local state from a previous apply, add"
  echo "    -migrate-state to that command to move it into this bucket"
  echo "    instead of starting fresh."
fi
