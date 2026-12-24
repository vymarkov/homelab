# Vaultwarden public URL surface (ADR-041). Terraform owns the namespace, the
# ConfigMap vaultwarden-public (DOMAIN, SSO_AUTHORITY) and the Tailscale
# Ingress. The workload (Deployment/Service/PVC), the CNPG database and its
# SopsSecrets are Argo Applications (app-vaultwarden*). The Pocket ID OIDC
# client, group and Secret/vaultwarden-oidc are operator CRs (ADR-037).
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

variable "vaultwarden_backup_bucket" {
  description = "Garage bucket for the nightly Vaultwarden /data archive (CronJob in argocd/apps/vaultwarden). Must be in object_storage_buckets."
  type        = string
  default     = "vaultwarden-backup"
}

# S3 credentials for the backup CronJob (ADR-041, spec OQ3). Same exception as
# verdaccio-s3: Garage values are per cluster, so no Git SopsSecret. Only with
# Garage; a cluster without it (the owner's prod has none) needs an owner-made Secret.
resource "kubernetes_secret_v1" "vaultwarden_backup_s3" {
  count = var.argocd_enabled && var.vaultwarden_enabled && var.object_storage_enabled ? 1 : 0

  metadata {
    name      = "vaultwarden-backup-s3"
    namespace = kubernetes_namespace_v1.vaultwarden[0].metadata[0].name
  }

  data = {
    AWS_ENDPOINT_URL      = local.object_storage_endpoint
    AWS_DEFAULT_REGION    = local.object_storage_region
    AWS_ACCESS_KEY_ID     = local.object_storage_access_key_id
    AWS_SECRET_ACCESS_KEY = local.object_storage_secret_access_key
    BUCKET                = var.vaultwarden_backup_bucket
  }

  lifecycle {
    precondition {
      condition     = contains(var.object_storage_buckets, var.vaultwarden_backup_bucket)
      error_message = "vaultwarden_backup_bucket must be in object_storage_buckets when Garage is on."
    }
  }
}

output "vaultwarden_url" {
  description = "Vaultwarden DOMAIN (Tailscale MagicDNS HTTPS). Null when Vaultwarden is off."
  value       = var.argocd_enabled && var.vaultwarden_enabled ? local.vaultwarden_url : null
}
