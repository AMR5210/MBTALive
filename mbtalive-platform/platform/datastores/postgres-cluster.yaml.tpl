# CloudNativePG Cluster CR. Uses a TimescaleDB-enabled Postgres image since the
# primary workload here is time-series delay/on-time-performance data - exactly
# what TimescaleDB's hypertables are built for.
apiVersion: postgresql.cnpg.io/v1
kind: Cluster
metadata:
  name: mbtalive-db
  namespace: ${namespace}
spec:
  instances: ${instances}
  imageName: timescale/timescaledb-ha:pg16-all

  postgresql:
    shared_preload_libraries:
      - timescaledb
    parameters:
      # Bounds RPO: without this, Postgres only ships a WAL segment when one
      # fills (16MB) or on an explicit switch, so a quiet period could leave
      # far more than a minute of data unarchived. Forces a switch at least
      # this often regardless of write volume - see the "Postgres backups"
      # section of docs/deployment.md for the actual RPO number
      # this buys.
      archive_timeout: "60s"

  bootstrap:
    initdb:
      database: mbtalive
      owner: mbtalive
      secret:
        name: mbtalive-db-credentials
      postInitSQL:
        - CREATE EXTENSION IF NOT EXISTS timescaledb;

  storage:
    size: 10Gi
    storageClass: ${storage_class}

  resources:
    requests:
      cpu: "250m"
      memory: "512Mi"
    limits:
      cpu: "1"
      memory: "1Gi"

  monitoring:
    enablePodMonitor: true # scraped by kube-prometheus-stack automatically
%{ if length(service_account_annotations) > 0 ~}

  # Cloud-identity annotation (IRSA role ARN on AWS / Workload Identity GSA
  # on GKE) for CNPG's own auto-created ServiceAccount, so the Barman Cloud
  # Plugin sidecar in each instance pod can reach the backup bucket without
  # static credentials - see terraform/modules/platform/backups.tf.
  serviceAccountTemplate:
    metadata:
      annotations:
%{ for key, value in service_account_annotations ~}
        ${key}: "${value}"
%{ endfor ~}
%{ endif ~}
%{ if backup_object_store_name != "" ~}

  # Continuous WAL archiving + base backups via the Barman Cloud Plugin -
  # see terraform/modules/platform/backups.tf for the ObjectStore this
  # references and why the plugin architecture, not the deprecated
  # in-core backup.barmanObjectStore stanza.
  plugins:
    - name: barman-cloud.cloudnative-pg.io
      isWALArchiver: true
      parameters:
        barmanObjectName: ${backup_object_store_name}
%{ endif ~}
