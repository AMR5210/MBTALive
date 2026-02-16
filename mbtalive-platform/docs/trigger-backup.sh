#!/usr/bin/env bash
# On-demand backup - the manual counterpart to the recurring ScheduledBackup
# CR in terraform/modules/platform/backups.tf. A Backup object is a one-shot
# action, not standing infrastructure, so it's triggered here with
# `kubectl apply` rather than declared as a permanent Terraform resource.
#
# Requires: kubectl pointed at the target cluster, and backups configured
# there (terraform/modules/platform's var.postgres_backup_destination_path
# non-empty - see environments/aws|gke/main.tf).
set -euo pipefail

NAMESPACE="mbtalive"
CLUSTER_NAME="mbtalive-db"
OBJECT_STORE_NAME="mbtalive-db-backups"
BACKUP_NAME="mbtalive-db-manual-$(date +%Y%m%d-%H%M%S)"

cat <<EOF | kubectl apply -f -
apiVersion: postgresql.cnpg.io/v1
kind: Backup
metadata:
  name: ${BACKUP_NAME}
  namespace: ${NAMESPACE}
spec:
  cluster:
    name: ${CLUSTER_NAME}
  method: plugin
  pluginConfiguration:
    name: barman-cloud.cloudnative-pg.io
    parameters:
      barmanObjectName: ${OBJECT_STORE_NAME}
EOF

echo "==> Triggered. Watching status (Ctrl-C once it's Completed):"
kubectl -n "${NAMESPACE}" get backup "${BACKUP_NAME}" -w
