# LiteLLM proxy. The chart is a local path because upstream no longer publishes it, see "Vendored
# chart" in docs/stage2/litellm.md for its source and how to refresh it. The chart version stays
# 1.0.0 across upstream tags, so the image tag in the values is what rolls a new revision.
resource "helm_release" "litellm" {
  count = var.litellm_enable ? 1 : 0

  depends_on = [
    kubernetes_namespace_v1.litellm,
    # Must land before any chart pod is scheduled, or one that does not set automount itself would
    # start with an API token mounted.
    kubernetes_default_service_account_v1.litellm,
    kubernetes_secret_v1.masterkey,
    kubernetes_secret_v1.env,
    kubernetes_secret_v1.db,
    kubernetes_stateful_set_v1.postgres,
  ]

  name      = "litellm"
  chart     = "${path.module}/vendor/litellm"
  namespace = local.litellm_namespace
  # Default 0 keeps every revision as a Secret that kube-apiserver holds in memory.
  max_history = 3
  wait        = true
  timeout     = 600

  values = [
    templatefile(
      "${path.module}/templates/litellm-values.tftpl",
      {
        replicas              = var.litellm_replicas
        image_tag             = var.litellm_image_tag
        service_name          = local.litellm_service_name
        db_name               = local.litellm_db_name
        masterkey_secret_name = kubernetes_secret_v1.masterkey[0].metadata[0].name
        env_secret_name       = kubernetes_secret_v1.env[0].metadata[0].name
        db_secret_name        = kubernetes_secret_v1.db[0].metadata[0].name
        postgres_service_name = kubernetes_service_v1.postgres[0].metadata[0].name
      }
    )
  ]
}
