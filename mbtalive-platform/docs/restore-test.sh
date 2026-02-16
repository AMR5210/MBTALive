#!/usr/bin/env bash
# Proves the backup is recoverable, not just a ScheduledBackup CR that's never
# been exercised: stands up a second CNPG Cluster that recovers from the same
# ObjectStore mbtalive-db backs up to (terraform/modules/platform/backups.tf),
# waits for Ready, checks delay_events data came back, times the run
# end-to-end for a measured RTO, then tears itself down.
#
# Recovery through the Barman Cloud Plugin uses bootstrap.recovery.source plus
# an externalClusters entry with a plugin stanza, not the deprecated
# bootstrap.recovery.backup shape. serverName identifies which cluster's
# backups to pull from the object store (shared per-bucket, not per-cluster) -
# always the *source* cluster's own name, "mbtalive-db", regardless of what
# this recovery cluster is named.
#
# Requires: kubectl pointed at the target cluster, backups configured
# there (var.postgres_backup_destination_path non-empty - see
# environments/aws|gke/main.tf), and at least one completed Backup
# already sitting in the object store. Run docs/trigger-backup.sh first
# and wait for it to reach Completed if you're not sure one exists yet.
set -euo pipefail

NAMESPACE="mbtalive"
SOURCE_CLUSTER="mbtalive-db"
OBJECT_STORE_NAME="mbtalive-db-backups"
RESTORE_CLUSTER="mbtalive-db-restore-test"
STORAGE_CLASS="${1:-}"

if [[ -z "${STORAGE_CLASS}" ]]; then
  echo "Usage: $0 <storage-class>   (gp3 on AWS, standard-rwo on GKE - the same value passed as storage_class to module.platform)" >&2
  exit 1
fi

START_TIME=$(date +%s)

echo "==> Creating recovery cluster ${RESTORE_CLUSTER}, recovering from ${SOURCE_CLUSTER} via ${OBJECT_STORE_NAME}"
cat <<EOF | kubectl apply -f -
apiVersion: postgresql.cnpg.io/v1
kind: Cluster
metadata:
  name: ${RESTORE_CLUSTER}
  namespace: ${NAMESPACE}
spec:
  instances: 1
  imageName: timescale/timescaledb-ha:pg16-all
  storage:
    size: 10Gi
    storageClass: ${STORAGE_CLASS}
  bootstrap:
    recovery:
      source: origin
  externalClusters:
    - name: origin
      plugin:
        name: barman-cloud.cloudnative-pg.io
        parameters:
          barmanObjectName: ${OBJECT_STORE_NAME}
          serverName: ${SOURCE_CLUSTER}
EOF

echo "==> Waiting for ${RESTORE_CLUSTER} to reach Ready (timeout 10m) - this is the real base-backup-pull + WAL-replay window, not simulated:"
kubectl -n "${NAMESPACE}" wait --for=condition=Ready "cluster.postgresql.cnpg.io/${RESTORE_CLUSTER}" --timeout=10m

RTO_SECONDS=$(( $(date +%s) - START_TIME ))
echo "==> Ready. Measured RTO for this run: ${RTO_SECONDS}s"

PRIMARY_POD=$(kubectl -n "${NAMESPACE}" get pods \
  -l "cnpg.io/cluster=${RESTORE_CLUSTER},role=primary" \
  -o jsonpath='{.items[0].metadata.name}')

echo "==> Verifying restored data (delay_events row count + most recent event time):"
kubectl -n "${NAMESPACE}" exec "${PRIMARY_POD}" -c postgres -- \
  psql -U postgres -d mbtalive -tAc \
  "SELECT count(*) AS rows, max(time) AS most_recent_event FROM delay_events;"

echo "==> Tearing down the recovery cluster - it was a test, not a standing replica:"
kubectl -n "${NAMESPACE}" delete "cluster.postgresql.cnpg.io/${RESTORE_CLUSTER}" --wait=true

echo "==> Verify, don't assume: confirming its PVC was actually reclaimed, not left orphaned:"
kubectl -n "${NAMESPACE}" get pvc -l "cnpg.io/cluster=${RESTORE_CLUSTER}"
echo "    (no rows above = cleaned up correctly; anything listed needs a manual kubectl delete pvc before this session ends)"

echo "==> Restore test complete. RTO for this run: ${RTO_SECONDS}s - record this figure (and the row count above) in your RPO/RTO notes; see docs/deployment.md's Postgres backups section."
