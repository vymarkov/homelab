# Longhorn distributed storage deployment
# Provides replicated block storage for the k3s cluster
# UI accessible via Tailscale private network

# Local variables for Longhorn configuration
locals {
  longhorn_system_namespace = "longhorn-system"

  # Base Longhorn settings
  longhorn_base_settings = [
    # Replica settings
    {
      name  = "persistence.defaultClassReplicaCount"
      value = "3"
    },
    # Set as default storage class
    {
      name  = "persistence.defaultClass"
      value = "true"
    },
    # Default filesystem type
    {
      name  = "persistence.defaultFsType"
      value = "ext4"
    },
    # UI service type
    {
      name  = "service.ui.type"
      value = "ClusterIP"
    },

    # Exclude NixOS nodes - Longhorn has PATH compatibility issues with NixOS
    # Label non-NixOS nodes with: kubectl label node <node-name> longhorn.io/node=true
    {
      name  = "longhornManager.nodeSelector.longhorn\\.io/node"
      value = "true"
      type  = "string"
    },
    {
      name  = "longhornDriver.nodeSelector.longhorn\\.io/node"
      value = "true"
      type  = "string"
    },
    {
      name  = "longhornUI.nodeSelector.longhorn\\.io/node"
      value = "true"
      type  = "string"
    },
    # System managed components (instance manager, engine, replica)
    {
      name  = "defaultSettings.systemManagedComponentsNodeSelector"
      value = "longhorn.io/node:true"
    },
    # Only create replicas on labeled nodes
    {
      name  = "defaultSettings.createDefaultDiskLabeledNodes"
      value = "true"
      type  = "string"
    }
  ]

  # S3 backup settings (only included when backup is enabled)
  longhorn_backup_settings = var.longhorn_backup_enabled ? [
    {
      name  = "defaultSettings.backupTarget"
      value = "s3://${var.longhorn_backup_s3_bucket}@${var.longhorn_backup_s3_region}/"
    },
    {
      name  = "defaultSettings.backupTargetCredentialSecret"
      value = "longhorn-s3-backup"
    }
  ] : []
}

resource "helm_release" "longhorn" {
  count = var.longhorn_enabled ? 1 : 0

  name             = "longhorn"
  repository       = "https://charts.longhorn.io"
  chart            = "longhorn"
  namespace        = local.longhorn_system_namespace
  create_namespace = true

  set = concat(local.longhorn_base_settings, local.longhorn_backup_settings)
}

# S3 credentials secret for Longhorn backups (conditional)
# Only created when longhorn_enabled and longhorn_backup_enabled = true
resource "kubernetes_secret_v1" "longhorn_s3_backup" {
  count = var.longhorn_enabled && var.longhorn_backup_enabled ? 1 : 0

  metadata {
    name      = "longhorn-s3-backup"
    namespace = local.longhorn_system_namespace
  }

  data = {
    AWS_ACCESS_KEY_ID     = var.longhorn_backup_s3_access_key
    AWS_SECRET_ACCESS_KEY = var.longhorn_backup_s3_secret_key
    AWS_ENDPOINTS         = var.longhorn_backup_s3_endpoint
  }

  depends_on = [helm_release.longhorn]
}

# RecurringJob for daily PostgreSQL backups (conditional)
# Only created when longhorn_enabled and longhorn_backup_enabled = true

# FIXME: deploy it as ArgoCD application instead of using Terraform 
# RecurringJob CRD does not exist during the first terraform apply, so we need to deploy it as a separate resource
resource "kubernetes_manifest" "postgresql_backup_job" {
  count = var.longhorn_enabled && var.longhorn_backup_enabled ? 1 : 0

  manifest = {
    apiVersion = "longhorn.io/v1beta2"
    kind       = "RecurringJob"
    metadata = {
      name      = "postgresql-daily-backup"
      namespace = local.longhorn_system_namespace
    }
    spec = {
      name        = "postgresql-daily-backup"
      task        = "backup"
      cron        = "0 2 * * *" # Daily at 2 AM UTC
      retain      = 7
      concurrency = 1
      labels = {
        "backup" = "postgresql"
      }
    }
  }

  depends_on = [
    helm_release.longhorn,
    kubernetes_secret_v1.longhorn_s3_backup
  ]
}

# Tailscale Ingress for Longhorn UI
resource "kubernetes_ingress_v1" "longhorn_tailscale" {
  count = var.longhorn_enabled && var.longhorn_ui_enabled ? 1 : 0

  metadata {
    name      = "longhorn"
    namespace = local.longhorn_system_namespace
  }

  spec {
    ingress_class_name = "tailscale"

    rule {
      http {
        path {
          path      = "/"
          path_type = "Prefix"
          backend {
            service {
              name = "longhorn-frontend"
              port {
                number = 80
              }
            }
          }
        }
      }
    }
  }

  depends_on = [helm_release.longhorn]
}
