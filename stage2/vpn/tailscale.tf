resource "kubernetes_secret_v1" "tailscale_auth_key" {
  count = var.tailscale_enable ? 1 : 0

  depends_on = [
    kubernetes_namespace_v1.vpn_namespace
  ]
  metadata {
    name      = "tailscale-auth-key"
    namespace = kubernetes_namespace_v1.vpn_namespace.metadata[0].name
  }

  data = {
    auth-key = var.tailscale_auth_key
  }

  lifecycle {
    ignore_changes = [metadata[0].labels]
  }
}

data "kubernetes_service_v1" "kubernetes_api" {
  count = var.tailscale_enable ? 1 : 0

  metadata {
    name      = "kubernetes"
    namespace = "default"
  }
}

resource "kubernetes_role_v1" "tailscale" {
  count = var.tailscale_enable ? 1 : 0

  metadata {
    name      = "tailscale"
    namespace = kubernetes_namespace_v1.vpn_namespace.metadata[0].name
  }

  rule {
    api_groups = [""]
    resources  = ["secrets"]
    verbs      = ["create"]
  }

  rule {
    api_groups     = [""]
    resource_names = ["tailscale-secret"]
    resources      = ["secrets"]
    verbs          = ["get", "update", "patch"]
  }
}

resource "kubernetes_service_account_v1" "tailscale" {
  count = var.tailscale_enable ? 1 : 0

  metadata {
    name      = "tailscale-sa"
    namespace = kubernetes_namespace_v1.vpn_namespace.metadata[0].name
  }
}

resource "kubernetes_role_binding_v1" "tailscale" {
  count = var.tailscale_enable ? 1 : 0

  metadata {
    name      = "tailscale"
    namespace = kubernetes_namespace_v1.vpn_namespace.metadata[0].name
  }

  subject {
    kind      = "ServiceAccount"
    name      = "tailscale-sa"
    namespace = kubernetes_namespace_v1.vpn_namespace.metadata[0].name
  }

  role_ref {
    kind      = "Role"
    name      = "tailscale"
    api_group = "rbac.authorization.k8s.io"
  }
}

resource "kubernetes_deployment_v1" "tailscale" {
  count = var.tailscale_enable ? 1 : 0

  timeouts {
    create = "5m"
    update = "5m"
    delete = "5m"
  }

  metadata {
    name      = "tailscale"
    namespace = kubernetes_namespace_v1.vpn_namespace.metadata[0].name
  }

  spec {
    replicas = 1

    selector {
      match_labels = {
        app = "tailscale"
      }
    }

    template {
      metadata {
        labels = {
          app = "tailscale"
        }
      }

      spec {
        service_account_name = kubernetes_service_account_v1.tailscale[0].metadata[0].name

        # Exit-node clients resolve DNS through this pod. CoreDNS rewrites gateway hosts to an
        # in-cluster ClusterIP that clients cannot reach, so use the node's resolver instead.
        dns_policy = "Default"

        # Without cluster DNS, tailscale's kubeclient (hard-coded https://kubernetes.default.svc)
        # cannot reach the API server to read and write its state secret.
        host_aliases {
          ip        = data.kubernetes_service_v1.kubernetes_api[0].spec[0].cluster_ip
          hostnames = ["kubernetes.default.svc"]
        }

        init_container {
          image = "busybox:1.38.0"
          name  = "sysctler"
          security_context {
            privileged = true
          }

          command = ["/bin/sh"]
          args    = ["-c", "sysctl -w net.ipv4.ip_forward=1 net.ipv6.conf.all.forwarding=1"]
        }

        container {
          image = "tailscale/tailscale:v1.104.7"
          name  = "tailscale"

          env {
            name  = "TS_EXTRA_ARGS"
            value = "--advertise-tags=tag:k8s-gateway --accept-routes --advertise-exit-node --advertise-routes=${var.tailscale_advertise_routes}"
          }

          # Names the device for what it is, a gateway, rather than after the host it happens
          # to run on. Naming it after the host makes the host itself lose the name.
          env {
            name  = "TS_HOSTNAME"
            value = "${var.hostname_prefix}-gateway"
          }

          env {
            name  = "TS_USERSPACE"
            value = "false"
          }

          # Unset, tailscaled defaults to iptables. Hosts without legacy iptables tables (Ubuntu 26.04)
          # then fail router setup with no NAT, so exit-node traffic is dropped while the pod looks healthy.
          env {
            name  = "TS_DEBUG_FIREWALL_MODE"
            value = "nftables"
          }

          env {
            name  = "TZ"
            value = var.tailscale_timezone
          }

          env {
            name  = "TS_KUBE_SECRET"
            value = "tailscale-secret"
          }

          env {
            name = "TS_AUTH_KEY"
            value_from {
              secret_key_ref {
                name = kubernetes_secret_v1.tailscale_auth_key[0].metadata[0].name
                key  = "auth-key"
              }
            }
          }

          resources {
            requests = {
              cpu    = "10m"
              memory = "256Mi"
            }
            limits = {
              memory = "256Mi"
            }
          }

          security_context {
            privileged = true
            capabilities {
              add = [
                "NET_ADMIN",
                "NET_RAW",
              ]
            }
          }

          volume_mount {
            name       = "tun-device"
            mount_path = "/dev/net/tun"
            read_only  = false
          }
        }
        volume {
          name = "tun-device"
          host_path {
            path = "/dev/net/tun"
          }
        }

      }
    }
  }
}
