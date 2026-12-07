# In-cluster S3 via Garage. Flag default false: prod/DR create nothing.

locals {
  garage_namespace = "garage"

  object_storage_endpoint = "http://garage.garage.svc.cluster.local:3900"
  object_storage_region   = "garage"

  object_storage_access_key_hex = one(random_id.object_storage_access_key_id[*].hex)
  object_storage_access_key_id = (
    var.object_storage_access_key_id != null
    ? var.object_storage_access_key_id
    : (local.object_storage_access_key_hex != null ? "GK${local.object_storage_access_key_hex}" : null)
  )
  object_storage_secret_access_key = (
    var.object_storage_secret_access_key != null
    ? var.object_storage_secret_access_key
    : one(random_id.object_storage_secret_access_key[*].hex)
  )
}

resource "kubernetes_namespace_v1" "garage" {
  count = var.object_storage_enabled ? 1 : 0

  metadata {
    name = local.garage_namespace
  }
}

resource "random_id" "object_storage_access_key_id" {
  count = var.object_storage_enabled && var.object_storage_access_key_id == null ? 1 : 0

  byte_length = 12
}

resource "random_id" "object_storage_secret_access_key" {
  count = var.object_storage_enabled && var.object_storage_secret_access_key == null ? 1 : 0

  byte_length = 32
}

resource "random_id" "garage_rpc" {
  count = var.object_storage_enabled ? 1 : 0

  byte_length = 32
}

# GARAGE_DEFAULT_* are honored only on first Garage start (--default-bucket).
# Changing bucket/keys in TF updates this Secret but not Garage data; recreate
# namespace/PVCs (or the k3d cluster) to re-bootstrap.
resource "kubernetes_secret_v1" "object_storage_credentials" {
  count = var.object_storage_enabled ? 1 : 0

  metadata {
    name      = "object-storage-credentials"
    namespace = kubernetes_namespace_v1.garage[0].metadata[0].name
  }

  data = {
    AWS_ENDPOINT_URL          = local.object_storage_endpoint
    AWS_REGION                = local.object_storage_region
    S3_BUCKET                 = var.object_storage_bucket
    AWS_ACCESS_KEY_ID         = local.object_storage_access_key_id
    AWS_SECRET_ACCESS_KEY     = local.object_storage_secret_access_key
    S3_FORCE_PATH_STYLE       = "true"
    GARAGE_DEFAULT_ACCESS_KEY = local.object_storage_access_key_id
    GARAGE_DEFAULT_SECRET_KEY = local.object_storage_secret_access_key
    GARAGE_DEFAULT_BUCKET     = var.object_storage_bucket
  }
}

resource "kubernetes_secret_v1" "garage_rpc" {
  count = var.object_storage_enabled ? 1 : 0

  metadata {
    name      = "garage-rpc"
    namespace = kubernetes_namespace_v1.garage[0].metadata[0].name
  }

  data = {
    GARAGE_RPC_SECRET = random_id.garage_rpc[0].hex
  }
}

resource "helm_release" "garage" {
  count = var.object_storage_enabled ? 1 : 0

  name             = "garage"
  chart            = "${path.module}/../helm/charts/garage"
  namespace        = kubernetes_namespace_v1.garage[0].metadata[0].name
  create_namespace = false

  values = [yamlencode({
    secrets = {
      credentials = kubernetes_secret_v1.object_storage_credentials[0].metadata[0].name
      rpc         = kubernetes_secret_v1.garage_rpc[0].metadata[0].name
    }
    buckets = var.object_storage_buckets
  })]

  depends_on = [
    kubernetes_namespace_v1.garage,
    kubernetes_secret_v1.object_storage_credentials,
    kubernetes_secret_v1.garage_rpc,
  ]
}

resource "kubernetes_network_policy_v1" "garage_default_deny_ingress" {
  count = var.object_storage_enabled && var.network_policies_enabled ? 1 : 0

  metadata {
    name      = "default-deny-ingress"
    namespace = kubernetes_namespace_v1.garage[0].metadata[0].name
  }

  spec {
    pod_selector {}
    policy_types = ["Ingress"]
  }
}

resource "kubernetes_network_policy_v1" "garage_allow_s3" {
  count = var.object_storage_enabled && var.network_policies_enabled ? 1 : 0

  metadata {
    name      = "allow-s3-from-platform-apps"
    namespace = kubernetes_namespace_v1.garage[0].metadata[0].name
  }

  spec {
    pod_selector {
      match_labels = {
        "app.kubernetes.io/name"     = "garage"
        "app.kubernetes.io/instance" = "garage"
      }
    }

    policy_types = ["Ingress"]

    ingress {
      from {
        namespace_selector {
          match_labels = {
            "kubernetes.io/metadata.name" = kubernetes_namespace_v1.platform_apps.metadata[0].name
          }
        }
      }

      from {
        namespace_selector {
          match_labels = {
            "kubernetes.io/metadata.name" = "postgresql"
          }
        }
      }

      # Vaultwarden /data backup CronJob (ADR-041).
      dynamic "from" {
        for_each = var.argocd_enabled && var.vaultwarden_enabled ? ["vaultwarden"] : []

        content {
          namespace_selector {
            match_labels = {
              "kubernetes.io/metadata.name" = from.value
            }
          }
        }
      }

      # Same-namespace Jobs (chart post-hook ensure-buckets) need S3 too.
      from {
        pod_selector {}
      }

      ports {
        protocol = "TCP"
        port     = 3900
      }
    }
  }
}

output "object_storage_buckets" {
  description = "Extra Garage buckets ensured by the chart Job. Null when object_storage_enabled is false."
  value       = var.object_storage_enabled ? var.object_storage_buckets : null
}

output "object_storage_endpoint" {
  description = "In-cluster Garage S3 endpoint (path-style). Null when object_storage_enabled is false."
  value       = var.object_storage_enabled ? local.object_storage_endpoint : null
}

output "object_storage_region" {
  description = "In-cluster Garage S3 region. Null when object_storage_enabled is false."
  value       = var.object_storage_enabled ? local.object_storage_region : null
}

output "object_storage_bucket" {
  description = "Default Garage bucket name. Null when object_storage_enabled is false."
  value       = var.object_storage_enabled ? var.object_storage_bucket : null
}

output "object_storage_access_key_id" {
  description = "Garage/S3 access key id. Null when object_storage_enabled is false."
  value       = var.object_storage_enabled ? local.object_storage_access_key_id : null
  sensitive   = true
}

output "object_storage_secret_access_key" {
  description = "Garage/S3 secret access key. Null when object_storage_enabled is false."
  value       = var.object_storage_enabled ? local.object_storage_secret_access_key : null
  sensitive   = true
}
