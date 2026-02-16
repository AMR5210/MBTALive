#!/usr/bin/env bash
# Local dev/test loop: stand up kind, apply the platform layer against it,
# verify the core resources come up, then tear it down. Run this before ever
# pointing Terraform at a real AWS/GCP account.
#
# Requires: docker (with a running daemon), kind, kubectl, helm, terraform.
set -euo pipefail

CLUSTER_NAME="mbtalive-dev"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TF_DIR="${SCRIPT_DIR}/../terraform/environments/kind"

echo "==> Creating kind cluster (${CLUSTER_NAME})"
kind create cluster --config "${SCRIPT_DIR}/cluster-config.yaml"

echo "==> terraform init/apply against the kind cluster"
cd "${TF_DIR}"
terraform init
terraform apply -auto-approve

echo "==> Waiting for core resources"
kubectl -n mbtalive wait --for=condition=Ready kafka/mbtalive --timeout=10m
kubectl -n mbtalive wait --for=condition=Ready cluster.postgresql.cnpg.io/mbtalive-db --timeout=5m
kubectl -n observability rollout status deployment/kube-prometheus-stack-grafana --timeout=3m

echo "==> Smoke test passed. Cluster is up at context kind-${CLUSTER_NAME}."
echo "    Grafana: kubectl -n observability port-forward svc/kube-prometheus-stack-grafana 3000:80"
echo ""
echo "==> Kafka/Postgres/observability are up, but Redis, MinIO's app"
echo "    credentials, and account-service's JWT key aren't yet - those come"
echo "    from Vault, which is deployed but still sealed/unconfigured (not"
echo "    something this unattended smoke test can drive, since"
echo "    docs/vault-bootstrap.sh's init step is deliberately interactive)."
echo "    Run it yourself if you need those services working:"
echo "        ${SCRIPT_DIR}/../docs/vault-bootstrap.sh kind"
echo ""
echo "==> Tear down with:"
echo "    ${SCRIPT_DIR}/../docs/teardown.sh kind"
