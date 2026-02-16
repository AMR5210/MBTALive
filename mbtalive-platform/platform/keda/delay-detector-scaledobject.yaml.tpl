# Scales the delay-detector Rollout on Kafka consumer lag rather than CPU -
# the signal that actually reflects whether this service is keeping up with
# mbta-raw-predictions, which CPU usage alone wouldn't show (a lagging
# consumer waiting on I/O looks idle, not busy). Safe to run >1 replica: see
# services/delay-detector/README.md's "Scaling" section - Kafka partition
# rebalancing handles it, no shared state between replicas.
apiVersion: keda.sh/v1alpha1
kind: ScaledObject
metadata:
  name: delay-detector
  namespace: ${namespace}
spec:
  scaleTargetRef:
    # apiVersion/kind explicit (KEDA otherwise assumes apps/v1 Deployment);
    # this targets an Argo Rollouts Rollout for deployment gating
    # (services/delay-detector/k8s/deployment.yaml). Rollouts expose the same
    # /scale subresource a Deployment does, so the HPA KEDA creates under the
    # hood drives it identically.
    apiVersion: argoproj.io/v1alpha1
    kind: Rollout
    name: delay-detector
  minReplicaCount: ${min_replicas}
  maxReplicaCount: ${max_replicas}
  cooldownPeriod: 120 # wait 2m of low lag before scaling back down - avoids flapping on a brief burst
  triggers:
    - type: kafka
      metadata:
        bootstrapServers: mbtalive-kafka-bootstrap.${namespace}.svc.cluster.local:9092
        consumerGroup: delay-detector
        topic: mbta-raw-predictions
        lagThreshold: "${lag_threshold}"
        activationLagThreshold: "1" # any lag at all activates scaling from zero
