# Coder public URL surface (ADR-007) — Terraform-owned ConfigMap + Tailscale Ingress.
# Workload (Helm) stays Argo Application platform-coder.
# ACCESS_URL / OIDC issuer derived from env + tailnet (same MagicDNS as Pocket ID).
# External auth (ADR-009): GitHub App client Secret + CODER_EXTERNAL_AUTH_0_* on ConfigMap.

locals {
  coder_namespace  = "coder"
  coder_ts_host    = "coder${local.ts_suffix}"
  coder_access_url = "https://${local.coder_ts_host}.${local.base_domain}"
  coder_service    = "coder"
  coder_port       = 80
  # Issuer is Pocket ID APP_URL (same formula as terraform/pocket-id.tf).
  coder_oidc_issuer_url      = "https://pocket-id${local.ts_suffix}.${local.base_domain}"
  coder_external_auth_active = var.coder_enabled && var.coder_external_auth_enabled
}

# Exists whenever Argo is deployed: Reloader lists `coder` (check-reloader-namespaces.sh).
resource "kubernetes_namespace_v1" "coder" {
  count = var.argocd_enabled || var.coder_enabled ? 1 : 0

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

  # ID/TYPE/APP_INSTALL_URL only when external auth is enabled so brownfield
  # Coder (OIDC-only) does not see a half-configured provider.
  data = merge(
    {
      CODER_ACCESS_URL      = local.coder_access_url
      CODER_OIDC_ISSUER_URL = local.coder_oidc_issuer_url
      INGRESS_HOST          = local.coder_ts_host
    },
    local.coder_external_auth_active ? {
      CODER_EXTERNAL_AUTH_0_ID              = "primary-github"
      CODER_EXTERNAL_AUTH_0_TYPE            = "github"
      CODER_EXTERNAL_AUTH_0_APP_INSTALL_URL = var.coder_github_app_install_url
    } : {}
  )
}

# ADR-005 bootstrap/seed exception (same as Secret/coder-oidc) — not a Git SopsSecret.
resource "kubernetes_secret_v1" "coder_github_external_auth" {
  count = local.coder_external_auth_active ? 1 : 0

  metadata {
    name      = "coder-github-external-auth"
    namespace = kubernetes_namespace_v1.coder[0].metadata[0].name
  }

  data = {
    client_id     = var.coder_github_app_client_id
    client_secret = var.coder_github_app_client_secret
  }

  lifecycle {
    precondition {
      condition = (
        length(var.coder_github_app_client_id) > 0 &&
        length(var.coder_github_app_client_secret) > 0 &&
        length(var.coder_github_app_install_url) > 0
      )
      error_message = "coder_external_auth_enabled requires coder_github_app_client_id, coder_github_app_client_secret, and coder_github_app_install_url."
    }
  }
}

# Tailscale Serve — host must match CODER_ACCESS_URL; chart ingress disabled in Argo values.
resource "kubernetes_ingress_v1" "coder_tailscale" {
  count = var.coder_enabled && var.tailscale_operator_enabled ? 1 : 0

  metadata {
    name        = "coder"
    namespace   = kubernetes_namespace_v1.coder[0].metadata[0].name
    annotations = merge(local.tailscale_ingress_annotations, local.homepage_annotations["coder"])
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
