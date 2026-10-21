# Backstage public URL surface (ADR-018). Terraform owns the namespace,
# ConfigMap backstage-public and the Tailscale Ingress; the workload (Helm)
# stays Argo Application app-backstage. The namespace is TF-owned as in
# terraform/coder.tf, because Secret/backstage-oidc (pocketid-oidc.tf) must
# land in it before Argo syncs.

locals {
  backstage_namespace = "backstage"
  backstage_ts_host   = "backstage${local.ts_suffix}"
  backstage_url       = "https://${local.backstage_ts_host}.${var.tailnet_network_name}.ts.net"
  backstage_service   = "backstage" # = fullnameOverride in argocd/apps/backstage/values.yaml
  backstage_port      = 7007
}

resource "kubernetes_namespace_v1" "backstage" {
  count = var.backstage_enabled ? 1 : 0

  metadata {
    name = local.backstage_namespace
  }
}

resource "kubernetes_config_map_v1" "backstage_public" {
  count = var.backstage_enabled ? 1 : 0

  metadata {
    name      = "backstage-public"
    namespace = kubernetes_namespace_v1.backstage[0].metadata[0].name
  }

  data = {
    BACKSTAGE_BASE_URL     = local.backstage_url
    AUTH_OIDC_METADATA_URL = "${local.pocket_id_app_url}/.well-known/openid-configuration"
  }
}

# Tailscale Serve — host must match BACKSTAGE_BASE_URL; chart ingress disabled in Argo values.
resource "kubernetes_ingress_v1" "backstage_tailscale" {
  count = var.backstage_enabled ? 1 : 0

  metadata {
    name        = "backstage"
    namespace   = kubernetes_namespace_v1.backstage[0].metadata[0].name
    annotations = merge(local.tailscale_ingress_annotations, local.homepage_annotations["backstage"])
  }

  spec {
    ingress_class_name = "tailscale"

    tls {
      hosts = [local.backstage_ts_host]
    }

    rule {
      http {
        path {
          path      = "/"
          path_type = "Prefix"
          backend {
            service {
              name = local.backstage_service
              port {
                number = local.backstage_port
              }
            }
          }
        }
      }
    }
  }

  depends_on = [kubernetes_config_map_v1.backstage_public]
}

output "backstage_url" {
  description = "Backstage base URL (Tailscale MagicDNS)"
  value       = var.backstage_enabled ? local.backstage_url : null
}
