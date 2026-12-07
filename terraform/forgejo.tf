# Forgejo public URL surface (ADR-043). Terraform owns the ConfigMap forgejo-public
# (ROOT_URL, DOMAIN, OIDC_DISCOVERY_URL), the Tailscale Ingress and the per-cluster
# S3 Secrets. The workload (Deployment, Service, PVC, backup CronJob), the CNPG
# database and its SopsSecrets are Argo Applications (app-forgejo*). The Pocket ID
# client, group and Secret/forgejo-oidc are in pocketid-oidc.tf.
#
# The Forgejo chart is not app-template, so the ApplicationSet passes it no
# global.tsSuffix; the per-cluster host reaches the pod through this ConfigMap
# (same idea as vaultwarden-public). Namespace: platform-apps (ADR-019).

locals {
  forgejo_ts_host = "forgejo${local.ts_suffix}"
  forgejo_fqdn    = "${local.forgejo_ts_host}.${local.base_domain}"
  forgejo_url     = "https://${local.forgejo_fqdn}"
  # Chart Service name: fullnameOverride forgejo + "-http".
  forgejo_service = "forgejo-http"
  forgejo_port    = 3000
}

resource "kubernetes_config_map_v1" "forgejo_public" {
  count = var.argocd_enabled && var.forgejo_enabled ? 1 : 0

  metadata {
    name      = "forgejo-public"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }

  data = {
    ROOT_URL = "${local.forgejo_url}/"
    DOMAIN   = local.forgejo_fqdn
    # The issuer must equal the discovery `issuer` byte for byte (MagicDNS HTTPS URL).
    OIDC_DISCOVERY_URL = "${local.pocket_id_app_url}/.well-known/openid-configuration"
  }
}

# Tailscale Serve: host must match ROOT_URL; chart ingress is disabled in the Argo values.
resource "kubernetes_ingress_v1" "forgejo_tailscale" {
  count = var.argocd_enabled && var.forgejo_enabled && var.tailscale_operator_enabled ? 1 : 0

  metadata {
    name        = "forgejo"
    namespace   = kubernetes_namespace_v1.platform_apps.metadata[0].name
    annotations = merge(local.tailscale_ingress_annotations, local.homepage_annotations["forgejo"])
  }

  spec {
    ingress_class_name = "tailscale"

    tls {
      hosts = [local.forgejo_ts_host]
    }

    rule {
      http {
        path {
          path      = "/"
          path_type = "Prefix"
          backend {
            service {
              name = local.forgejo_service
              port {
                number = local.forgejo_port
              }
            }
          }
        }
      }
    }
  }

  depends_on = [kubernetes_config_map_v1.forgejo_public]
}

# S3 for LFS, attachments, avatars and packages (app.ini [storage], keys MINIO_*).
# ADR-005 exception, same reason as verdaccio-s3: Garage values are per cluster, so
# no Git SopsSecret. Only with Garage; a cluster without it needs an owner-made Secret.
resource "kubernetes_secret_v1" "forgejo_s3" {
  count = var.argocd_enabled && var.forgejo_enabled && var.object_storage_enabled ? 1 : 0

  metadata {
    name      = "forgejo-s3"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }

  data = {
    # MINIO_ENDPOINT takes host:port; TLS is the separate MINIO_USE_SSL (false for Garage).
    MINIO_ENDPOINT          = trimprefix(local.object_storage_endpoint, "http://")
    MINIO_LOCATION          = local.object_storage_region
    MINIO_BUCKET            = var.forgejo_data_bucket
    MINIO_ACCESS_KEY_ID     = local.object_storage_access_key_id
    MINIO_SECRET_ACCESS_KEY = local.object_storage_secret_access_key
  }

  lifecycle {
    precondition {
      condition     = contains(var.object_storage_buckets, var.forgejo_data_bucket)
      error_message = "forgejo_data_bucket must be in object_storage_buckets when Garage is on."
    }
  }
}

# Credentials for the dump CronJob (values-backup.yaml), gated apart from the install
# (ADR-043 D4/D10).
resource "kubernetes_secret_v1" "forgejo_backup_s3" {
  count = var.argocd_enabled && var.forgejo_enabled && var.forgejo_backup_enabled && var.object_storage_enabled ? 1 : 0

  metadata {
    name      = "forgejo-backup-s3"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }

  data = {
    AWS_ENDPOINT_URL      = local.object_storage_endpoint
    AWS_DEFAULT_REGION    = local.object_storage_region
    AWS_ACCESS_KEY_ID     = local.object_storage_access_key_id
    AWS_SECRET_ACCESS_KEY = local.object_storage_secret_access_key
    BUCKET                = var.forgejo_backup_bucket
  }

  lifecycle {
    precondition {
      condition     = contains(var.object_storage_buckets, var.forgejo_backup_bucket)
      error_message = "forgejo_backup_bucket must be in object_storage_buckets when Garage is on."
    }
  }
}

output "forgejo_url" {
  description = "Forgejo ROOT_URL host (Tailscale MagicDNS HTTPS). Null when Forgejo is off."
  value       = var.argocd_enabled && var.forgejo_enabled ? local.forgejo_url : null
}
