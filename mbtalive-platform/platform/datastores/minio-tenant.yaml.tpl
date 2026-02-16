# MinIO Tenant CR (via the MinIO Operator Helm chart). S3-API-compatible object
# storage, self-hosted - the sink-writer service and llm-gateway's Knowledge
# Base ingestion both use the standard AWS S3 SDK against this endpoint, so
# swapping to real S3/GCS later is a config change, not a code change.
apiVersion: minio.min.io/v2
kind: Tenant
metadata:
  name: mbtalive-datalake
  namespace: ${namespace}
  labels:
    app: mbtalive-datalake
spec:
  pools:
    - servers: ${server_count}
      name: pool-0
      volumesPerServer: 1
      volumeClaimTemplate:
        metadata:
          name: data
        spec:
          accessModes: ["ReadWriteOnce"]
          resources:
            requests:
              storage: 20Gi
          storageClassName: ${storage_class}
  mountPath: /export
  requestAutoCert: false
  configuration:
    name: mbtalive-datalake-env-config
---
apiVersion: v1
kind: Secret
metadata:
  name: mbtalive-datalake-env-config
  namespace: ${namespace}
type: Opaque
stringData:
  # Root credentials - rotated/generated at apply time via Terraform's random_password,
  # never committed. See terraform/modules/platform/datastores.tf.
  config.env: |
    export MINIO_ROOT_USER="${root_user}"
    export MINIO_ROOT_PASSWORD="${root_password}"
