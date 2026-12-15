# Longhorn keeps blocks the filesystem has freed until a trim, so actual size only grows without one.
# The default group covers every volume with no recurring job of its own, recreated PVCs included.
resource "kubectl_manifest" "recurring_job_filesystem_trim" {
  depends_on = [helm_release.longhorn]

  yaml_body = yamlencode({
    apiVersion = "longhorn.io/v1beta2"
    kind       = "RecurringJob"
    metadata = {
      name      = "filesystem-trim"
      namespace = kubernetes_namespace_v1.longhorn.metadata[0].name
    }
    spec = {
      name        = "filesystem-trim"
      task        = "filesystem-trim"
      cron        = "0 3 * * *"
      groups      = ["default"]
      retain      = 0
      concurrency = 1
    }
  })
}
