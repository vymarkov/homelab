# Vaultwarden public URL surface (ADR-041). Terraform owns the namespace, the
# ConfigMap vaultwarden-public (DOMAIN, SSO_AUTHORITY) and the Tailscale
# Ingress. The workload (Deployment/Service/PVC), the CNPG database and its
# SopsSecrets are Argo Applications (app-vaultwarden*). The Pocket ID OIDC
# client, group and Secret/vaultwarden-oidc are in pocketid-oidc.tf.
#
# DOMAIN must be the public HTTPS URL (WebAuthn + Web Crypto), which is
# per-cluster MagicDNS, so this follows the Pocket ID pattern: TF ConfigMap +
# TF Ingress, chart ingress off.

locals {
  vaultwarden_namespace = "vaultwarden"
  vaultwarden_ts_host   = "vaultwarden${local.ts_suffix}"
  vaultwarden_url       = "https://${local.vaultwarden_ts_host}.${local.base_domain}"
  # app-template names the main Service after the Argo Application.
  vaultwarden_service = "app-vaultwarden"
  vaultwarden_port    = 80
}

# Present whenever Argo is, not only when vaultwarden_enabled: the shared
# Reloader values list this namespace, and a listed namespace that does not
# exist fails the platform-reloader sync (scripts/check-reloader-namespaces.sh).
# Same gate as the Pocket ID and Coder namespaces.
resource "kubernetes_namespace_v1" "vaultwarden" {
  count = var.argocd_enabled ? 1 : 0

  metadata {
    name = local.vaultwarden_namespace
  }
}

resource "kubernetes_config_map_v1" "vaultwarden_public" {
  count = var.argocd_enabled && var.vaultwarden_enabled ? 1 : 0

  metadata {
    name      = "vaultwarden-public"
    namespace = kubernetes_namespace_v1.vaultwarden[0].metadata[0].name
  }

  data = {
    DOMAIN = local.vaultwarden_url
    # Issuer without a trailing path; it must equal the discovery `issuer`
    # byte for byte (the MagicDNS HTTPS URL, not the ClusterIP).
    SSO_AUTHORITY = local.pocket_id_app_url
    INGRESS_HOST  = local.vaultwarden_ts_host
  }
}

# Tailscale Serve: host must match DOMAIN; chart ingress is disabled in the
# Argo values.
resource "kubernetes_ingress_v1" "vaultwarden_tailscale" {
  count = var.argocd_enabled && var.vaultwarden_enabled && var.tailscale_operator_enabled ? 1 : 0

  metadata {
    name        = "vaultwarden"
    namespace   = kubernetes_namespace_v1.vaultwarden[0].metadata[0].name
    annotations = merge(local.tailscale_ingress_annotations, local.homepage_annotations["vaultwarden"])
  }

  spec {
    ingress_class_name = "tailscale"

    tls {
      hosts = [local.vaultwarden_ts_host]
    }

    rule {
      http {
        path {
          path      = "/"
          path_type = "Prefix"
          backend {
            service {
              name = local.vaultwarden_service
              port {
                number = local.vaultwarden_port
              }
            }
          }
        }
      }
    }
  }

  depends_on = [kubernetes_config_map_v1.vaultwarden_public]
}

output "vaultwarden_namespace" {
  description = "Vaultwarden namespace. Null when Argo CD is off. examples/complete vaultwarden-smtp uses this so the ConfigMap waits on the namespace."
  value       = var.argocd_enabled ? kubernetes_namespace_v1.vaultwarden[0].metadata[0].name : null
}

output "vaultwarden_url" {
  description = "Vaultwarden DOMAIN (Tailscale MagicDNS HTTPS). Null when Vaultwarden is off."
  value       = var.argocd_enabled && var.vaultwarden_enabled ? local.vaultwarden_url : null
}
