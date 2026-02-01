# Atuin shell history sync server deployment
# Uses PostgreSQL database from CNPG cluster
# Accessible only via Tailscale private network

# Deploy Atuin using bjw-s app-template chart
resource "helm_release" "atuin" {
  count = var.atuin_enabled ? 1 : 0

  name             = "atuin"
  repository       = "oci://ghcr.io/bjw-s-labs/helm"
  chart            = "app-template"
  version          = "4.6.2"
  namespace        = "atuin"
  create_namespace = true

  values = [yamlencode({
    controllers = {
      main = {
        containers = {
          main = {
            image = {
              repository = "ghcr.io/atuinsh/atuin"
              tag        = "v18.11.0"
            }
            args = ["server", "start"]
            env = {
              ATUIN_HOST              = "0.0.0.0"
              ATUIN_PORT              = "8888"
              ATUIN_OPEN_REGISTRATION = tostring(var.atuin_open_registration)
              ATUIN_DB_URI            = "postgresql://atuin:${random_password.postgresql_atuin_user[0].result}@postgresql-cluster-rw.postgresql.svc.cluster.local:5432/atuin"
            }
            resources = {
              requests = {
                memory = "64Mi"
                cpu    = "50m"
              }
              limits = {
                memory = "256Mi"
                cpu    = "200m"
              }
            }
          }
        }
        pod = {
          # Schedule on Longhorn nodes
          nodeSelector = {
            "longhorn.io/node" = "true"
          }
        }
      }
    }

    service = {
      main = {
        controller = "main"
        type       = "ClusterIP"
        ports = {
          http = {
            port = 8888
          }
        }
      }
    }
  })]

  depends_on = [
    helm_release.postgresql_cluster,
    helm_release.tailscale_operator
  ]
}

# Tailscale Ingress to expose Atuin on the private Tailnet
# This creates a machine named "atuin" accessible at https://atuin.<tailnet>.ts.net
resource "kubernetes_ingress_v1" "atuin_tailscale" {
  count = var.atuin_enabled ? 1 : 0

  metadata {
    name      = "atuin"
    namespace = "atuin"
  }

  spec {
    ingress_class_name = "tailscale"

    tls {
      hosts = ["atuin"]
    }

    rule {
      http {
        path {
          path      = "/"
          path_type = "Prefix"
          backend {
            service {
              name = "atuin"
              port {
                number = 8888
              }
            }
          }
        }
      }
    }
  }

  depends_on = [helm_release.atuin]
}

# Output the Atuin sync address for client configuration
output "atuin_sync_address" {
  description = "Atuin sync server address (via Tailscale)"
  value       = var.atuin_enabled ? "https://atuin.${var.tailnet_network_name}.ts.net" : null
}
