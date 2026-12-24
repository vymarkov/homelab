# Forgejo public URL surface (ADR-043). Terraform owns the ConfigMap forgejo-public
# (ROOT_URL, DOMAIN, OIDC_DISCOVERY_URL), the Tailscale Ingress and the per-cluster
# S3 Secrets. The workload (Deployment, Service, PVC, backup CronJob), the CNPG
# database and its SopsSecrets are Argo Applications (app-forgejo*). The Pocket ID
# client, group and Secret/forgejo-oidc are operator CRs (ADR-037).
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

  # S3 provider: forgejo_s3_endpoint when set (prod: R2), else the in-cluster Garage.
  forgejo_s3_external     = var.forgejo_s3_endpoint != null
  forgejo_s3_available    = local.forgejo_s3_external || var.object_storage_enabled
  forgejo_s3_endpoint_url = local.forgejo_s3_external ? var.forgejo_s3_endpoint : local.object_storage_endpoint
  forgejo_s3_region       = local.forgejo_s3_external ? coalesce(var.forgejo_s3_region, "auto") : local.object_storage_region
  forgejo_s3_access_key_id = (
    local.forgejo_s3_external ? var.forgejo_s3_access_key_id : local.object_storage_access_key_id
  )
  forgejo_s3_secret_access_key = (
    local.forgejo_s3_external ? var.forgejo_s3_secret_access_key : local.object_storage_secret_access_key
  )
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

  # Forgejo reads Secret/forgejo-s3 by secretKeyRef; without an S3 provider the Secret
  # is not created and the pod stays in CreateContainerConfigError. Fail the plan instead.
  lifecycle {
    precondition {
      condition     = local.forgejo_s3_available
      error_message = "forgejo_enabled needs S3 for Forgejo: set object_storage_enabled (Garage) or forgejo_s3_endpoint."
    }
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

# Non-secret S3 config (endpoint, TLS flag, region, bucket name) — not a Secret,
# ADR-005: only actual secrets go into kubernetes_secret_v1.
resource "kubernetes_config_map_v1" "forgejo_s3_config" {
  count = var.argocd_enabled && var.forgejo_enabled && local.forgejo_s3_available ? 1 : 0

  metadata {
    name      = "forgejo-s3-config"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }

  data = {
    # MINIO_ENDPOINT takes host[:port]; TLS is the separate MINIO_USE_SSL.
    MINIO_ENDPOINT = replace(local.forgejo_s3_endpoint_url, "/^https?:\\/\\//", "")
    MINIO_USE_SSL  = startswith(local.forgejo_s3_endpoint_url, "https://") ? "true" : "false"
    MINIO_LOCATION = local.forgejo_s3_region
    MINIO_BUCKET   = var.forgejo_data_bucket
  }

  lifecycle {
    precondition {
      condition     = local.forgejo_s3_external || contains(var.object_storage_buckets, var.forgejo_data_bucket)
      error_message = "forgejo_data_bucket must be in object_storage_buckets when Garage is used."
    }
  }
}

# S3 credentials for LFS, attachments, avatars and packages (app.ini [storage]).
# ADR-005 exception, same reason as verdaccio-s3: the values are per cluster
# (Garage keys are generated per cluster, R2 keys per environment), so no Git SopsSecret.
resource "kubernetes_secret_v1" "forgejo_s3" {
  count = var.argocd_enabled && var.forgejo_enabled && local.forgejo_s3_available ? 1 : 0

  metadata {
    name      = "forgejo-s3"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }

  data = {
    MINIO_ACCESS_KEY_ID     = local.forgejo_s3_access_key_id
    MINIO_SECRET_ACCESS_KEY = local.forgejo_s3_secret_access_key
  }

  depends_on = [kubernetes_config_map_v1.forgejo_s3_config]
}

# Credentials for the dump CronJob (values-backup.yaml), gated apart from the install
# (ADR-043 D4/D10).
resource "kubernetes_secret_v1" "forgejo_backup_s3" {
  count = var.argocd_enabled && var.forgejo_enabled && var.forgejo_backup_enabled && local.forgejo_s3_available ? 1 : 0

  metadata {
    name      = "forgejo-backup-s3"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }

  data = {
    AWS_ENDPOINT_URL      = local.forgejo_s3_endpoint_url
    AWS_DEFAULT_REGION    = local.forgejo_s3_region
    AWS_ACCESS_KEY_ID     = local.forgejo_s3_access_key_id
    AWS_SECRET_ACCESS_KEY = local.forgejo_s3_secret_access_key
    BUCKET                = var.forgejo_backup_bucket
  }

  lifecycle {
    precondition {
      condition     = local.forgejo_s3_external || contains(var.object_storage_buckets, var.forgejo_backup_bucket)
      error_message = "forgejo_backup_bucket must be in object_storage_buckets when Garage is used."
    }
  }
}

output "forgejo_url" {
  description = "Forgejo ROOT_URL host (Tailscale MagicDNS HTTPS). Null when Forgejo is off."
  value       = var.argocd_enabled && var.forgejo_enabled ? local.forgejo_url : null
}
