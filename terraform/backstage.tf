# Backstage public URL surface (ADR-018). Terraform owns ConfigMap
# backstage-public and the Tailscale Ingress; the workload (Helm) stays Argo
# Application app-backstage. All of it lives in the shared namespace
# platform-apps (ADR-019, terraform/namespaces.tf), which exists before Argo
# syncs, so Secret/backstage-oidc (pocketid-oidc.tf) lands there first.

locals {
  backstage_ts_host = "backstage${local.ts_suffix}"
  backstage_url     = "https://${local.backstage_ts_host}.${var.tailnet_network_name}.ts.net"
  backstage_service = "backstage" # = fullnameOverride in argocd/apps/backstage/values.yaml
  backstage_port    = 7007
}

resource "kubernetes_config_map_v1" "backstage_public" {
  count = var.backstage_enabled ? 1 : 0

  metadata {
    name      = "backstage-public"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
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
    namespace   = kubernetes_namespace_v1.platform_apps.metadata[0].name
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

# ADR-005 bootstrap/seed exception (same as Secret/coder-github-external-auth)
# — not a Git SopsSecret. Reuses the Argo CD repo token (Vitaly, 2026-10-25):
# read-only Contents on vymarkov/k8s-homelab (ADR-018 §5). One rotation in the
# SOPS tfvars updates both Secrets on the next apply; then restart Backstage.
resource "kubernetes_secret_v1" "backstage_github" {
  count = var.backstage_enabled ? 1 : 0

  metadata {
    name      = "backstage-github"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }

  data = {
    GITHUB_TOKEN = var.argocd_github_token
  }

  lifecycle {
    precondition {
      condition     = length(var.argocd_github_token) > 0
      error_message = "backstage_enabled requires argocd_github_token (Backstage reuses it for the private catalog-info.yaml, ADR-018 §5)."
    }
  }
}

output "backstage_url" {
  description = "Backstage base URL (Tailscale MagicDNS)"
  value       = var.backstage_enabled ? local.backstage_url : null
}
