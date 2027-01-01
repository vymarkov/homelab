# Pocket ID public URL surface (ADR-006) — Terraform-owned ConfigMap + Tailscale Ingress.
# Workload (Deployment/Service) stays Argo Application platform-pocket-id.
# APP_URL is derived from env + tailnet (same MagicDNS formula as Argo CD / Atuin TF).

locals {
  pocket_id_namespace = "pocket-id"
  pocket_id_ts_host   = "pocket-id${local.ts_suffix}"
  pocket_id_app_url   = "https://${local.pocket_id_ts_host}.${local.base_domain}"
  pocket_id_service   = "platform-pocket-id"
  pocket_id_port      = 1411
}

resource "kubernetes_namespace_v1" "pocket_id" {
  count = var.argocd_enabled ? 1 : 0

  metadata {
    name = local.pocket_id_namespace
    labels = {
      "resource-policy" = "enforce-resources"
    }
  }
}

resource "kubernetes_config_map_v1" "pocket_id_public" {
  count = var.argocd_enabled ? 1 : 0

  metadata {
    name      = "pocket-id-public"
    namespace = kubernetes_namespace_v1.pocket_id[0].metadata[0].name
  }

  data = {
    APP_URL      = local.pocket_id_app_url
    INGRESS_HOST = local.pocket_id_ts_host
  }
}

# Tailscale Serve — host must match APP_URL; chart ingress disabled in Argo values.
resource "kubernetes_ingress_v1" "pocket_id_tailscale" {
  count = var.argocd_enabled && var.tailscale_operator_enabled ? 1 : 0

  metadata {
    name        = "pocket-id"
    namespace   = kubernetes_namespace_v1.pocket_id[0].metadata[0].name
    annotations = merge(local.tailscale_ingress_annotations, local.homepage_annotations["pocket-id"])
  }

  spec {
    ingress_class_name = "tailscale"

    tls {
      hosts = [local.pocket_id_ts_host]
    }

    rule {
      http {
        path {
          path      = "/"
          path_type = "Prefix"
          backend {
            service {
              name = local.pocket_id_service
              port {
                number = local.pocket_id_port
              }
            }
          }
        }
      }
    }
  }

  depends_on = [kubernetes_config_map_v1.pocket_id_public]
}

# STATIC_API_KEY — operator-supplied UUID via var.pocketid_api_token /
# POCKETID_API_TOKEN (set before plan; not SopsSecret, not random_password).
# See https://pocket-id.org/docs/configuration/environment-variables
resource "kubernetes_secret_v1" "pocket_id_static_api" {
  count = var.argocd_enabled ? 1 : 0

  metadata {
    name      = "pocket-id-static-api"
    namespace = kubernetes_namespace_v1.pocket_id[0].metadata[0].name
  }

  data = {
    STATIC_API_KEY = var.pocketid_api_token
  }
}

output "pocket_id_namespace" {
  description = "Pocket ID namespace. Null when Argo CD is off. examples/complete pocket-id-smtp uses this so the ConfigMap waits on the namespace."
  value       = var.argocd_enabled ? kubernetes_namespace_v1.pocket_id[0].metadata[0].name : null
}

output "pocket_id_app_url" {
  description = "Pocket ID APP_URL / OIDC issuer base (Tailscale MagicDNS)"
  value       = var.argocd_enabled ? local.pocket_id_app_url : null
}
