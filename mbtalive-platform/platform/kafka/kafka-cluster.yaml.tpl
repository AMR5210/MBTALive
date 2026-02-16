# Strimzi Kafka CR - real upstream Apache Kafka in KRaft mode (no ZooKeeper).
# A Kubernetes custom resource, so it applies identically on EKS, GKE, or kind.
apiVersion: kafka.strimzi.io/v1beta2
kind: KafkaNodePool
metadata:
  name: dual-role
  namespace: ${namespace}
  labels:
    strimzi.io/cluster: mbtalive
spec:
  replicas: ${broker_count}
  roles:
    - controller
    - broker
  storage:
    type: jbod
    volumes:
      - id: 0
        type: persistent-claim
        size: 20Gi
        deleteClaim: true
---
apiVersion: kafka.strimzi.io/v1beta2
kind: Kafka
metadata:
  name: mbtalive
  namespace: ${namespace}
  annotations:
    strimzi.io/node-pools: enabled
    strimzi.io/kraft: enabled
spec:
  kafka:
    version: 3.8.0
    metadataVersion: 3.8-IV0
    listeners:
      - name: plain
        port: 9092
        type: internal
        tls: false
      - name: tls
        port: 9093
        type: internal
        tls: true
    config:
      offsets.topic.replication.factor: ${replication_factor}
      transaction.state.log.replication.factor: ${replication_factor}
      transaction.state.log.min.isr: 1
      default.replication.factor: ${replication_factor}
      min.insync.replicas: 1
    resources:
      requests:
        cpu: "500m"
        memory: "1Gi"
      limits:
        cpu: "1"
        memory: "2Gi"
  entityOperator:
    topicOperator: {}
    userOperator: {}
  # kafka-exporter produces consumer-group lag metrics (kafka_consumergroup_lag),
  # the source for the Kafka lag panel and the growing-lag SLO alert.
  kafkaExporter:
    topicRegex: ".*"
    groupRegex: ".*"
---
# Scrape the kafka-exporter pod into Prometheus. The kube-prometheus-stack
# values leave podMonitorSelector open, so this PodMonitor is auto-discovered.
apiVersion: monitoring.coreos.com/v1
kind: PodMonitor
metadata:
  name: kafka-exporter
  namespace: ${namespace}
  labels:
    strimzi.io/cluster: mbtalive
spec:
  selector:
    matchLabels:
      strimzi.io/name: mbtalive-kafka-exporter
  podMetricsEndpoints:
    - path: /metrics
      port: tcp-prometheus
