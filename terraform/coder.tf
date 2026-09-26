# Coder public URL surface (ADR-007) — Terraform-owned ConfigMap + Tailscale Ingress.
# Workload (Helm) stays Argo Application platform-coder.
# ACCESS_URL / OIDC issuer derived from env + tailnet (same MagicDNS as Pocket ID).

locals {
  coder_namespace  = "coder"
  coder_ts_host    = "coder${local.ts_suffix}"
  coder_access_url = "https://${local.coder_ts_host}.${var.tailnet_network_name}.ts.net"
  coder_service    = "coder"
  coder_port       = 80
  # Issuer is Pocket ID APP_URL (same formula as terraform/pocket-id.tf).
  coder_oidc_issuer_url = "https://pocket-id${local.ts_suffix}.${var.tailnet_network_name}.ts.net"
}

resource "kubernetes_namespace_v1" "coder" {
  count = var.coder_enabled ? 1 : 0

  metadata {
    name = local.coder_namespace
  }
}

resource "kubernetes_config_map_v1" "coder_public" {
  count = var.coder_enabled ? 1 : 0

  metadata {
    name      = "coder-public"
    namespace = kubernetes_namespace_v1.coder[0].metadata[0].name
  }

  data = {
    CODER_ACCESS_URL      = local.coder_access_url
    CODER_OIDC_ISSUER_URL = local.coder_oidc_issuer_url
    INGRESS_HOST          = local.coder_ts_host
  }
}

# Tailscale Serve — host must match CODER_ACCESS_URL; chart ingress disabled in Argo values.
resource "kubernetes_ingress_v1" "coder_tailscale" {
  count = var.coder_enabled ? 1 : 0

  metadata {
    name        = "coder"
    namespace   = kubernetes_namespace_v1.coder[0].metadata[0].name
    annotations = local.tailscale_ingress_annotations
  }

  spec {
    ingress_class_name = "tailscale"

    tls {
      hosts = [local.coder_ts_host]
    }

    rule {
      http {
        path {
          path      = "/"
          path_type = "Prefix"
          backend {
            service {
              name = local.coder_service
              port {
                number = local.coder_port
              }
            }
          }
        }
      }
    }
  }

  depends_on = [kubernetes_config_map_v1.coder_public]
}

output "coder_access_url" {
  description = "Coder CODER_ACCESS_URL (Tailscale MagicDNS)"
  value       = var.coder_enabled ? local.coder_access_url : null
}
