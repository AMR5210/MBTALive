#!/usr/bin/env bash
# Safe teardown for one substrate environment (aws|gke|kind). Encodes the
# ordering explained in deployment.md: delete the namespaces (which
# forces the StatefulSet-backed PVCs, and therefore the cloud disks behind
# them, to actually delete) BEFORE destroying the cluster - terraform destroy
# alone leaves those disks orphaned and billing.
set -euo pipefail

ENVIRONMENT="${1:-}"
if [[ "$ENVIRONMENT" != "aws" && "$ENVIRONMENT" != "gke" && "$ENVIRONMENT" != "kind" ]]; then
  echo "usage: $0 <aws|gke|kind>" >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TF_DIR="${SCRIPT_DIR}/../terraform/environments/${ENVIRONMENT}"

echo "==> Deleting mbtalive/observability/vault namespaces first (forces PVC/disk deletion)"
# vault has its own PVC too (Raft integrated storage, see
# modules/platform/vault.tf's server.dataStorage) - same orphaned-disk risk
# as mbtalive/observability if this were skipped.
kubectl delete namespace mbtalive observability vault --ignore-not-found --wait=true

echo "==> terraform destroy in ${TF_DIR}"
cd "${TF_DIR}"
terraform destroy

if [[ "$ENVIRONMENT" == "kind" ]]; then
  echo "==> Deleting local kind cluster"
  kind delete cluster --name mbtalive-dev
  echo "Done - no cloud verification needed for a local kind cluster."
  exit 0
fi

echo ""
echo "==> terraform destroy finished. Now VERIFY - don't assume:"
if [[ "$ENVIRONMENT" == "aws" ]]; then
  echo "    aws ec2 describe-volumes --filters Name=status,Values=available"
  echo "    aws ec2 describe-nat-gateways --filter Name=state,Values=available"
  echo "    aws eks list-clusters"
  echo "    Vault's KMS unseal key is scheduled for deletion, not gone yet -"
  echo "    AWS enforces a minimum 7-day wait (see environments/aws/main.tf's"
  echo "    aws_kms_key.vault_unseal comment). Expected, not a leak."
else
  echo "    gcloud compute disks list"
  echo "    gcloud container clusters list"
  echo "    Vault's KMS key ring/crypto key will still show up in Cloud KMS -"
  echo "    GCP doesn't support deleting these at all (see"
  echo "    environments/gke/main.tf's google_kms_key_ring comment). Expected,"
  echo "    not a leak - the underlying key material is what actually"
  echo "    stops costing anything."
fi
echo "    Then check the billing/cost console the next day to confirm the spend actually stopped."
echo ""
echo "    The Terraform state backend bucket (docs/bootstrap-state-backend.sh)"
echo "    is expected to still be there - it's deliberately not part of this"
echo "    teardown, not a leak. See \"Terraform state backend\" in"
echo "    docs/deployment.md for why."
