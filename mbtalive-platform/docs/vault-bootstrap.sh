#!/usr/bin/env bash
# Standing up any environment means running this, not a bare `terraform
# apply`: Vault deploys sealed and unconfigured, and nothing that depends on
# it (its own KV engine, the Kubernetes auth method, the real secret values,
# ESO's ClusterSecretStore) can be configured until `vault operator init`
# produces a real token. See terraform/modules/platform/vault.tf's header
# comment for the full reasoning and docs/deployment.md for how this fits the
# rest of the deployment.
#
# Requires: terraform, kubectl, the vault CLI, jq, and (for aws|gke) real
# cloud credentials already configured.
set -euo pipefail

ENVIRONMENT="${1:-}"
if [[ "$ENVIRONMENT" != "aws" && "$ENVIRONMENT" != "gke" && "$ENVIRONMENT" != "kind" ]]; then
  echo "usage: $0 <aws|gke|kind>" >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TF_DIR="${SCRIPT_DIR}/../terraform/environments/${ENVIRONMENT}"
INIT_OUTPUT="${SCRIPT_DIR}/.vault-init-output.json" # gitignored - see .gitignore

cd "${TF_DIR}"

echo "==> Phase 1: terraform apply (cluster + platform + a sealed, unconfigured Vault)"
terraform init
terraform apply -var="vault_bootstrap_enabled=false"

echo "==> Waiting for the Vault pod to exist"
kubectl -n vault wait --for=condition=PodScheduled pod/vault-0 --timeout=5m

echo "==> Starting kubectl port-forward to Vault (background)"
kubectl -n vault port-forward svc/vault 8200:8200 >/tmp/vault-port-forward.log 2>&1 &
PORT_FORWARD_PID=$!
trap 'kill "${PORT_FORWARD_PID}" 2>/dev/null || true' EXIT

export VAULT_ADDR="http://127.0.0.1:8200"

echo "==> Waiting for Vault to answer (sealed/uninitialized is fine - just needs to respond)"
for _ in $(seq 1 30); do
  if curl -s -o /dev/null "${VAULT_ADDR}/v1/sys/health"; then break; fi
  sleep 2
done

ALREADY_INITIALIZED="$(vault status -format=json 2>/dev/null | jq -r '.initialized' || echo false)"

if [[ "$ENVIRONMENT" == "kind" && "$ALREADY_INITIALIZED" != "true" ]]; then
  echo ""
  echo "!!! kind's Vault uses the default Shamir seal (no cloud KMS to"
  echo "    auto-unseal against - see modules/platform/variables.tf's"
  echo "    vault_seal_hcl). This script doesn't automate the manual"
  echo "    multi-key unseal dance that requires. Run these yourself:"
  echo "      vault operator init"
  echo "      vault operator unseal   (x3, with three of the five key shares)"
  echo "    then re-run this script - it detects Vault is already"
  echo "    initialized and skips straight to phase 2."
  exit 1
fi

if [[ "$ALREADY_INITIALIZED" == "true" ]]; then
  echo "==> Vault is already initialized - skipping init, going straight to phase 2."
  echo "    (If you don't still have the root token from the original init,"
  echo "    phase 2 below will fail to authenticate - see Vault's own"
  echo "    generate-root process to mint a new one from the recovery keys,"
  echo "    or tear down and start fresh.)"
  echo ""
  read -r -s -p "Paste the Vault root token: " ROOT_TOKEN
  echo ""
else
  echo "==> Initializing Vault (one-time). aws/gke use recovery keys (a KMS"
  echo "    seal auto-unseals; recovery keys are only for rare operations"
  echo "    like regenerating a root token later) - kept to a single"
  echo "    share/threshold of 1 here for a single-operator environment;"
  echo "    a real production Vault would split these across several"
  echo "    trusted people (Shamir secret sharing) at a higher threshold."
  vault operator init -format=json -recovery-shares=1 -recovery-threshold=1 >"${INIT_OUTPUT}"
  chmod 600 "${INIT_OUTPUT}"

  echo ""
  echo "!!! Vault has been initialized. ${INIT_OUTPUT} now holds the root"
  echo "    token and recovery keys IN PLAINTEXT. It's gitignored, but that"
  echo "    only protects against committing it by accident - copy it"
  echo "    somewhere durable (a password manager) right now. You'll need"
  echo "    it again if you ever have to regenerate a root token."
  echo ""
  read -r -p "Press Enter once you've saved ${INIT_OUTPUT} somewhere safe..."

  ROOT_TOKEN="$(jq -r '.root_token' "${INIT_OUTPUT}")"
fi

export VAULT_TOKEN="${ROOT_TOKEN}"

echo "==> Phase 2: terraform apply (Vault KV engine, Kubernetes auth method, secret values, ESO wiring)"
terraform apply -var="vault_bootstrap_enabled=true"

echo ""
echo "==> Done. This root token can do anything in Vault - consider revoking"
echo "    it now that setup is complete (re-establish the port-forward if"
echo "    this session's has already ended):"
echo "      VAULT_ADDR=http://127.0.0.1:8200 VAULT_TOKEN=${ROOT_TOKEN} vault token revoke -self"
