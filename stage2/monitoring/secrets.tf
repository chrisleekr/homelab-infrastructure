# Helm values are printed in plan output and kept in every Helm release revision, so credentials live
# here and the chart reads them by Secret name or mounted file path.
resource "kubernetes_secret_v1" "grafana_admin" {
  metadata {
    name      = "grafana-admin"
    namespace = kubernetes_namespace_v1.monitoring_namespace.metadata[0].name
  }

  data = {
    "admin-user"     = "admin"
    "admin-password" = random_password.grafana_admin_password.result
  }
}

# Mounted at /etc/alertmanager/secrets/alertmanager-credentials/<key>.
resource "kubernetes_secret_v1" "alertmanager_credentials" {
  metadata {
    name      = "alertmanager-credentials"
    namespace = kubernetes_namespace_v1.monitoring_namespace.metadata[0].name
  }

  data = {
    "slack-token"   = var.prometheus_alertmanager_slack_credentials
    "webhook-token" = var.prometheus_alertmanager_webhook_token
  }
}

# Mounted at /etc/prometheus/secrets/prometheus-minio-tokens/<key>.
resource "kubernetes_secret_v1" "prometheus_minio_tokens" {
  metadata {
    name      = "prometheus-minio-tokens"
    namespace = kubernetes_namespace_v1.monitoring_namespace.metadata[0].name
  }

  data = {
    cluster  = var.prometheus_minio_job_bearer_token
    node     = var.prometheus_minio_job_node_bearer_token
    bucket   = var.prometheus_minio_job_bucket_bearer_token
    resource = var.prometheus_minio_job_resource_bearer_token
  }
}
