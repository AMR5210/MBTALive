# Alertmanager routing for kube-prometheus-stack, merged as an additional Helm
# values layer over kube-prometheus-stack-values.yaml (later `values` entries
# win). Separate file because it needs var.alertmanager_slack_webhook_url,
# which the static base values file can't reference.
#
# One receiver, not per-severity routing: every alert in slo-alerts.yaml is
# severity: warning, so there's nothing to route on. The "default" receiver
# carries slack_configs when the webhook is set and none when it's empty - an
# empty string disables Slack (same convention as var.vault_seal_hcl and
# var.postgres_backup_destination_path), and a receiver with no integrations is
# a silent no-op.
alertmanager:
  config:
    route:
      receiver: "default"
    receivers:
      - name: "default"
%{ if slack_webhook_url != "" ~}
        slack_configs:
          - api_url: "${slack_webhook_url}"
            channel: "#mbtalive-alerts"
            send_resolved: true
            title: '{{ .CommonAnnotations.summary }}'
            text: '{{ .CommonAnnotations.description }}'
%{ endif ~}
