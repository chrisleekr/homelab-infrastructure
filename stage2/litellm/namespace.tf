# Namespace is only created when the module is enabled, to avoid orphaned namespaces.

resource "kubernetes_namespace_v1" "litellm" {
  count = var.litellm_enable ? 1 : 0

  metadata {
    name = "litellm"

    labels = {
      "app.kubernetes.io/managed-by" = "terraform"
      "app.kubernetes.io/part-of"    = "homelab"
    }
  }
}

# The proxy holds every upstream provider key and no pod here calls the Kubernetes API, so keep an
# API token out of all of them. The proxy, the migrations Job and Postgres each turn it off on their
# own pod spec. This covers any pod in the namespace that does not set the field.
resource "kubernetes_default_service_account_v1" "litellm" {
  count = var.litellm_enable ? 1 : 0

  metadata {
    namespace = local.litellm_namespace
  }

  automount_service_account_token = false
}
