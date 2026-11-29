
resource "random_password" "grafana_admin_password" {
  length  = 16
  special = false
}

locals {
  prometheus_rules = fileset("${path.module}/prometheus-rules", "*.tftpl")
}

resource "kubectl_manifest" "prometheus_rules" {
  for_each = { for rule in local.prometheus_rules : rule => rule }

  depends_on = [
    kubernetes_namespace_v1.monitoring_namespace
  ]

  yaml_body = templatefile(
    "${path.module}/prometheus-rules/${each.value}",
    {
      namespace = kubernetes_namespace_v1.monitoring_namespace.metadata[0].name
    }
  )
}

resource "helm_release" "prometheus_operator" {
  # The Secret references below order the Secrets before this release.
  depends_on = [
    kubernetes_namespace_v1.monitoring_namespace,
    kubectl_manifest.prometheus_rules
  ]

  name       = "kube-prometheus-stack"
  repository = "https://prometheus-community.github.io/helm-charts"
  chart      = "kube-prometheus-stack"
  version    = "94.2.1"
  namespace  = kubernetes_namespace_v1.monitoring_namespace.metadata[0].name
  # Default 0 keeps every revision as a Secret that kube-apiserver holds in memory.
  max_history = 3
  timeout     = 360 # 6 minutes for Prometheus and Grafana startup
  wait        = true

  values = [
    templatefile(
      "${path.module}/templates/prometheus-stack-values.tftpl",
      {
        grafana_admin_secret = kubernetes_secret_v1.grafana_admin.metadata[0].name

        persistence_storage_class_name = var.prometheus_persistence_storage_class_name
        persistence_size               = var.prometheus_persistence_size

        alertmanager_slack_channel = var.prometheus_alertmanager_slack_channel
        alertmanager_secret        = kubernetes_secret_v1.alertmanager_credentials.metadata[0].name

        alertmanager_webhook_url = var.prometheus_alertmanager_webhook_url
        # Only whether a token is set reaches the values. Keeping the values non-sensitive also
        # makes their plan diff readable.
        alertmanager_webhook_auth = nonsensitive(var.prometheus_alertmanager_webhook_token != "")

        prometheus_minio_secret = kubernetes_secret_v1.prometheus_minio_tokens.metadata[0].name

        node_exporter_external_targets = var.prometheus_node_exporter_external_targets
      }
    )
  ]
}
