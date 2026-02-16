# Topics are partitioned by MBTA route ID, not round-robin - Kafka only guarantees
# ordering within a partition, and correct delay-delta computation needs in-order
# events per route/trip. ${partitions} covers every subway route (Red, Orange,
# Blue, Green x4 branches, Mattapan, Silver) with room to spare.
apiVersion: kafka.strimzi.io/v1beta2
kind: KafkaTopic
metadata:
  name: mbta-raw-predictions
  namespace: ${namespace}
  labels:
    strimzi.io/cluster: mbtalive
spec:
  partitions: ${partitions}
  replicas: ${replication_factor}
  config:
    retention.ms: 86400000 # 24h - predictions are ephemeral, only needed for near-real-time processing
    cleanup.policy: delete
---
apiVersion: kafka.strimzi.io/v1beta2
kind: KafkaTopic
metadata:
  name: mbta-raw-vehicles
  namespace: ${namespace}
  labels:
    strimzi.io/cluster: mbtalive
spec:
  partitions: ${partitions}
  replicas: ${replication_factor}
  config:
    retention.ms: 86400000
    cleanup.policy: delete
---
apiVersion: kafka.strimzi.io/v1beta2
kind: KafkaTopic
metadata:
  name: mbta-raw-alerts
  namespace: ${namespace}
  labels:
    strimzi.io/cluster: mbtalive
spec:
  partitions: ${partitions}
  replicas: ${replication_factor}
  config:
    retention.ms: 604800000 # 7d - alerts are lower volume and worth keeping longer for the Insights tab
    cleanup.policy: delete
---
apiVersion: kafka.strimzi.io/v1beta2
kind: KafkaTopic
metadata:
  name: mbta-delay-events
  namespace: ${namespace}
  labels:
    strimzi.io/cluster: mbtalive
spec:
  partitions: ${partitions}
  replicas: ${replication_factor}
  config:
    retention.ms: 2592000000 # 30d - this is the derived, business-meaningful stream; keep it longest
    cleanup.policy: delete
---
# Produced by llm-gateway: Bedrock-generated alert summaries and delay-pattern
# explanations. Handoff point to the push-notification path downstream.
apiVersion: kafka.strimzi.io/v1beta2
kind: KafkaTopic
metadata:
  name: mbta-notifications
  namespace: ${namespace}
  labels:
    strimzi.io/cluster: mbtalive
spec:
  partitions: ${partitions}
  replicas: ${replication_factor}
  config:
    retention.ms: 604800000 # 7d
    cleanup.policy: delete
---
# Produced by account-service on every commute create/update/delete, consumed
# by commute-notifier to materialize a view of every rider's saved commute.
# Log-COMPACTED (not time-retained like the streams above): the topic is a
# changelog keyed by commute id, so compaction keeps only the latest state per
# commute and a delete is a tombstone (nil value). A durable table-as-a-stream,
# not an ephemeral feed, so a restarted consumer can rebuild full state by
# replaying from the beginning.
apiVersion: kafka.strimzi.io/v1beta2
kind: KafkaTopic
metadata:
  name: mbta-commutes
  namespace: ${namespace}
  labels:
    strimzi.io/cluster: mbtalive
spec:
  partitions: ${partitions}
  replicas: ${replication_factor}
  config:
    cleanup.policy: compact
    # Compact aggressively so a rehydrating consumer replays close to just the
    # live set rather than a long tail of superseded versions.
    min.cleanable.dirty.ratio: "0.1"
    delete.retention.ms: 86400000 # 24h to propagate tombstones before they're collected
---
# Device push-token changelog: which APNs device tokens belong to which user.
# Produced by the app-side registration path (via account-service), consumed by
# apns-pusher to materialize a user -> tokens map for delivery. Log-COMPACTED,
# keyed by device token: compaction keeps the latest per device and an
# unregister is a tombstone (nil value). Same table-as-a-stream shape as
# mbta-commutes above.
apiVersion: kafka.strimzi.io/v1beta2
kind: KafkaTopic
metadata:
  name: mbta-device-tokens
  namespace: ${namespace}
  labels:
    strimzi.io/cluster: mbtalive
spec:
  partitions: ${partitions}
  replicas: ${replication_factor}
  config:
    cleanup.policy: compact
    min.cleanable.dirty.ratio: "0.1"
    delete.retention.ms: 86400000 # 24h to propagate tombstones before they're collected
