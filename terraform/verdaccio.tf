# Verdaccio public URL + Secrets (ADR-026). Terraform owns verdaccio-s3,
# verdaccio-htpasswd, verdaccio-public, the Tailscale Ingress and the
# NetworkPolicy. The workload is Argo Application app-verdaccio (no
# helm_release, no Terraform-created Application).

locals {
  verdaccio_ts_host = "verdaccio${local.ts_suffix}"
  verdaccio_url     = "https://${local.verdaccio_ts_host}.${var.tailnet_network_name}.ts.net"

  verdaccio_s3_endpoint = var.object_storage_enabled ? local.object_storage_endpoint : var.verdaccio_s3_endpoint
  verdaccio_s3_region   = var.object_storage_enabled ? local.object_storage_region : var.verdaccio_s3_region
  verdaccio_s3_bucket   = var.object_storage_enabled ? var.verdaccio_bucket : var.verdaccio_s3_bucket
  verdaccio_s3_access_key_id = (
    var.object_storage_enabled ? local.object_storage_access_key_id : var.verdaccio_s3_access_key_id
  )
  verdaccio_s3_secret_access_key = (
    var.object_storage_enabled ? local.object_storage_secret_access_key : var.verdaccio_s3_secret_access_key
  )

  # Prefer features.<profile>.yaml; DR test uses disaster-recovery-test.yaml (no features. prefix).
  verdaccio_overlay_path = (
    fileexists("${path.module}/../argocd/config/features.${var.argocd_features_profile}.yaml")
    ? "${path.module}/../argocd/config/features.${var.argocd_features_profile}.yaml"
    : "${path.module}/../argocd/config/${var.argocd_features_profile}.yaml"
  )
  # Missing file, or empty/comment-only YAML (yamldecode null → concat fails): try falls back to [].
  # (coalesce breaks on heterogeneous overlay items, e.g. entries with valueFiles.)
  verdaccio_overlay_apps = try(concat(yamldecode(file(local.verdaccio_overlay_path)), []), [])
  verdaccio_overlay_enabled = contains([
    for item in local.verdaccio_overlay_apps : item.name
    if try(tostring(item.enabled), "") == "true"
  ], "app-verdaccio")
}

variable "verdaccio_enabled" {
  description = "Create Verdaccio Secrets, public ConfigMap, Tailscale Ingress and NetworkPolicy (workload is Argo app-verdaccio)"
  type        = bool
  default     = false
}

variable "verdaccio_bucket" {
  description = "Garage/S3 bucket name for Verdaccio when object_storage_enabled is true. Must be in object_storage_buckets."
  type        = string
  default     = "verdaccio"
}

variable "verdaccio_s3_endpoint" {
  description = "S3 endpoint when Garage is off (Hetzner). Required with verdaccio_enabled && !object_storage_enabled."
  type        = string
  default     = ""
}

variable "verdaccio_s3_region" {
  description = "S3 region when Garage is off."
  type        = string
  default     = ""
}

variable "verdaccio_s3_bucket" {
  description = "S3 bucket when Garage is off."
  type        = string
  default     = ""
}

variable "verdaccio_s3_access_key_id" {
  description = "S3 access key id when Garage is off."
  type        = string
  default     = ""
  sensitive   = true
}

variable "verdaccio_s3_secret_access_key" {
  description = "S3 secret access key when Garage is off."
  type        = string
  default     = ""
  sensitive   = true
}

variable "verdaccio_htpasswd" {
  description = "Pre-built htpasswd bcrypt lines (htpasswd -nbB). Terraform does not hash."
  type        = string
  default     = ""
  sensitive   = true
}

# Overlay-vs-flag mismatch: warn only (Decision 27.7 / follow-up 3). A failed
# check is a warning, not a plan error, and creates no resources (zero diff).
check "verdaccio_profile" {
  assert {
    condition     = var.verdaccio_enabled == local.verdaccio_overlay_enabled
    error_message = "verdaccio_enabled (${var.verdaccio_enabled}) disagrees with Argo overlay for profile ${var.argocd_features_profile} enabling app-verdaccio (${local.verdaccio_overlay_enabled}). Workload is git; Secrets are Terraform."
  }
}

resource "kubernetes_secret_v1" "verdaccio_s3" {
  count = var.verdaccio_enabled ? 1 : 0

  metadata {
    name      = "verdaccio-s3"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }

  data = {
    AWS_S3_ENDPOINT       = local.verdaccio_s3_endpoint
    AWS_DEFAULT_REGION    = local.verdaccio_s3_region
    AWS_S3_BUCKET         = local.verdaccio_s3_bucket
    AWS_ACCESS_KEY_ID     = local.verdaccio_s3_access_key_id
    AWS_SECRET_ACCESS_KEY = local.verdaccio_s3_secret_access_key
  }

  lifecycle {
    precondition {
      condition     = var.argocd_enabled
      error_message = "verdaccio_enabled requires argocd_enabled (nothing would run the workload)."
    }
    precondition {
      condition = var.object_storage_enabled ? contains(var.object_storage_buckets, var.verdaccio_bucket) : (
        length(var.verdaccio_s3_endpoint) > 0 &&
        length(var.verdaccio_s3_region) > 0 &&
        length(var.verdaccio_s3_bucket) > 0 &&
        length(var.verdaccio_s3_access_key_id) > 0 &&
        length(var.verdaccio_s3_secret_access_key) > 0
      )
      error_message = "When Garage is on, verdaccio_bucket must be in object_storage_buckets (the plural list; the bootstrap bucket does not count). When Garage is off, set verdaccio_s3_endpoint/region/bucket/access_key_id/secret_access_key."
    }
  }
}

# ADR-005 exception: htpasswd is per-cluster and bcrypt must not be re-salted
# on every plan (Decision 34).
resource "kubernetes_secret_v1" "verdaccio_htpasswd" {
  count = var.verdaccio_enabled ? 1 : 0

  metadata {
    name      = "verdaccio-htpasswd"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }

  data = {
    htpasswd = var.verdaccio_htpasswd
  }

  lifecycle {
    precondition {
      condition     = length(var.verdaccio_htpasswd) > 0
      error_message = "verdaccio_enabled requires verdaccio_htpasswd (pre-built bcrypt lines from htpasswd -nbB)."
    }
  }
}

resource "kubernetes_config_map_v1" "verdaccio_public" {
  count = var.verdaccio_enabled ? 1 : 0

  metadata {
    name      = "verdaccio-public"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }

  data = {
    VERDACCIO_PUBLIC_URL = local.verdaccio_url
  }
}

resource "kubernetes_ingress_v1" "verdaccio_tailscale" {
  count = var.verdaccio_enabled && var.tailscale_operator_enabled ? 1 : 0

  metadata {
    name        = "verdaccio"
    namespace   = kubernetes_namespace_v1.platform_apps.metadata[0].name
    annotations = merge(local.tailscale_ingress_annotations, local.homepage_annotations["verdaccio"])
  }

  spec {
    ingress_class_name = "tailscale"

    tls {
      hosts = [local.verdaccio_ts_host]
    }

    rule {
      http {
        path {
          path      = "/"
          path_type = "Prefix"
          backend {
            service {
              name = "verdaccio"
              port {
                number = 4873
              }
            }
          }
        }
      }
    }
  }
}

resource "kubernetes_network_policy_v1" "verdaccio_allow_ingress" {
  count = var.network_policies_enabled && var.verdaccio_enabled ? 1 : 0

  metadata {
    name      = "verdaccio-allow-ingress"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }

  spec {
    pod_selector {
      match_labels = {
        "app.kubernetes.io/name" = "verdaccio"
      }
    }
    policy_types = ["Ingress"]

    ingress {
      from {
        namespace_selector {
          match_labels = {
            "kubernetes.io/metadata.name" = "tailscale-system"
          }
        }
      }
      ports {
        protocol = "TCP"
        port     = 4873
      }
    }
  }
}

output "verdaccio_url" {
  description = "Verdaccio Tailscale URL. Null when verdaccio_enabled is false."
  value       = var.verdaccio_enabled ? local.verdaccio_url : null
}
