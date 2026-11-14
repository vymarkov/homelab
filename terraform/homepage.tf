# Homepage public URL (ADR-013). Always deployed. Workload stays Argo
# Application app-homepage. Ingress is Terraform-owned, same as Pocket ID and
# Coder, and is not itself a discovered tile. The namespace is shared with that
# Argo app, same as kubernetes_namespace_v1.coder.

locals {
  homepage_namespace = "homepage"
  homepage_ts_host   = "homepage${local.ts_suffix}"
  homepage_url       = "https://${local.homepage_ts_host}.${var.tailnet_network_name}.ts.net"
  homepage_service   = "homepage"
  homepage_port      = 3000
}

# Namespace/ConfigMap were count-gated; always-on now. Keep addresses stable if state has [0].
moved {
  from = kubernetes_namespace_v1.homepage[0]
  to   = kubernetes_namespace_v1.homepage
}

moved {
  from = kubernetes_config_map_v1.homepage_public[0]
  to   = kubernetes_config_map_v1.homepage_public
}

# Count reintroduced (tailscale_operator_enabled). Reverse prior always-on move.
moved {
  from = kubernetes_ingress_v1.homepage_tailscale
  to   = kubernetes_ingress_v1.homepage_tailscale[0]
}

resource "kubernetes_namespace_v1" "homepage" {
  metadata {
    name = local.homepage_namespace
  }
}

resource "kubernetes_config_map_v1" "homepage_public" {
  metadata {
    name      = "homepage-public"
    namespace = kubernetes_namespace_v1.homepage.metadata[0].name
  }

  data = {
    HOMEPAGE_EXTERNAL_URL = local.homepage_url
    HOMEPAGE_ALLOWED_HOST = "${local.homepage_ts_host}.${var.tailnet_network_name}.ts.net"
    HOMEPAGE_OIDC_ISSUER  = local.pocket_id_app_url
  }
}

resource "kubernetes_ingress_v1" "homepage_tailscale" {
  count = var.tailscale_operator_enabled ? 1 : 0

  metadata {
    name        = "homepage"
    namespace   = kubernetes_namespace_v1.homepage.metadata[0].name
    annotations = local.tailscale_ingress_annotations
  }

  spec {
    ingress_class_name = "tailscale"

    tls {
      hosts = [local.homepage_ts_host]
    }

    rule {
      http {
        path {
          path      = "/"
          path_type = "Prefix"
          backend {
            service {
              name = local.homepage_service
              port {
                number = local.homepage_port
              }
            }
          }
        }
      }
    }
  }

  depends_on = [kubernetes_config_map_v1.homepage_public]
}

output "homepage_url" {
  description = "Homepage public URL (Tailscale MagicDNS)"
  value       = local.homepage_url
}
