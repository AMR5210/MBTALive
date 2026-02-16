# sink-writer consumes 4 topics under one "sink-writer" consumer group, but
# Kafka tracks lag per topic-partition independently - so this needs one
# trigger per topic. KEDA scales on whichever trigger reports the highest lag.
apiVersion: keda.sh/v1alpha1
kind: ScaledObject
metadata:
  name: sink-writer
  namespace: ${namespace}
spec:
  scaleTargetRef:
    # apiVersion/kind explicit (KEDA otherwise assumes apps/v1 Deployment);
    # this targets an Argo Rollouts Rollout for deployment gating
    # (services/sink-writer/k8s/deployment.yaml). Rollouts expose the same
    # /scale subresource a Deployment does, so the HPA KEDA creates under the
    # hood drives it identically.
    apiVersion: argoproj.io/v1alpha1
    kind: Rollout
    name: sink-writer
  minReplicaCount: ${min_replicas}
  maxReplicaCount: ${max_replicas}
  cooldownPeriod: 120
  triggers:
    - type: kafka
      metadata:
        bootstrapServers: mbtalive-kafka-bootstrap.${namespace}.svc.cluster.local:9092
        consumerGroup: sink-writer
        topic: mbta-raw-predictions
        lagThreshold: "${lag_threshold}"
        activationLagThreshold: "1"
    - type: kafka
      metadata:
        bootstrapServers: mbtalive-kafka-bootstrap.${namespace}.svc.cluster.local:9092
        consumerGroup: sink-writer
        topic: mbta-raw-vehicles
        lagThreshold: "${lag_threshold}"
        activationLagThreshold: "1"
    - type: kafka
      metadata:
        bootstrapServers: mbtalive-kafka-bootstrap.${namespace}.svc.cluster.local:9092
        consumerGroup: sink-writer
        topic: mbta-raw-alerts
        lagThreshold: "${lag_threshold}"
        activationLagThreshold: "1"
    - type: kafka
      metadata:
        bootstrapServers: mbtalive-kafka-bootstrap.${namespace}.svc.cluster.local:9092
        consumerGroup: sink-writer
        topic: mbta-delay-events
        lagThreshold: "${lag_threshold}"
        activationLagThreshold: "1"
