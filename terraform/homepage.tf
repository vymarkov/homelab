# Homepage public URL (ADR-013). Workload stays Argo Application app-homepage.
# Ingress is Terraform-owned, same as Pocket ID and Coder, and is not itself
# a discovered tile. The namespace is shared with that Argo app, same as
# kubernetes_namespace_v1.coder.

locals {
  homepage_namespace = "homepage"
  homepage_ts_host   = "homepage${local.ts_suffix}"
  homepage_url       = "https://${local.homepage_ts_host}.${var.tailnet_network_name}.ts.net"
  homepage_service   = "homepage"
  homepage_port      = 3000
}

resource "kubernetes_namespace_v1" "homepage" {
  count = var.homepage_enabled ? 1 : 0

  metadata {
    name = local.homepage_namespace
  }
}

resource "kubernetes_config_map_v1" "homepage_public" {
  count = var.homepage_enabled ? 1 : 0

  metadata {
    name      = "homepage-public"
    namespace = kubernetes_namespace_v1.homepage[0].metadata[0].name
  }

  data = {
    HOMEPAGE_EXTERNAL_URL = local.homepage_url
    HOMEPAGE_ALLOWED_HOST = "${local.homepage_ts_host}.${var.tailnet_network_name}.ts.net"
    HOMEPAGE_OIDC_ISSUER  = local.pocket_id_app_url
  }
}

resource "kubernetes_ingress_v1" "homepage_tailscale" {
  count = var.homepage_enabled ? 1 : 0

  metadata {
    name        = "homepage"
    namespace   = kubernetes_namespace_v1.homepage[0].metadata[0].name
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
