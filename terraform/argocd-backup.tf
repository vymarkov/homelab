# Argo CD backup to S3 and disaster recovery (Terraform)
# - Argo CD is deployed via Helm (argocd.tf). This file adds:
# - Argo CD Operator (for import during DR; CRDs + controller)
# - Secret for backup key + S3 credentials
# - Custom backup CronJob (exports Helm-deployed Argo CD to S3, format compatible with operator import)
# - ArgoCDExport (storage-only, for DR import source) and ArgoCD CR with spec.import when restoring

variable "argocd_operator_version" {
  description = "Argo CD Operator version (tag or commit) for kustomize install"
  type        = string
  default     = "v0.10.0"
}

variable "argocd_operator_util_image" {
  description = "Container image for Argo CD export/backup Job (operator util image)"
  type        = string
  default     = "quay.io/jmckind/argocd-operator-util"
}

variable "argocd_operator_util_tag" {
  description = "Tag for Argo CD operator util image"
  type        = string
  default     = "v0.0.15"
}

variable "argocd_backup_schedule" {
  description = "Cron schedule for Argo CD backup Job (e.g. \"0 2 * * *\" for daily at 02:00)"
  type        = string
  default     = "0 2 * * *"
}

variable "argocd_backup_s3_key_prefix" {
  description = "S3 key prefix for Argo CD backup object (e.g. \"backups/\" or \"\")"
  type        = string
  default     = ""
}

variable "argocd_backup_app_repo_url" {
  description = "Git repo URL for Argo CD backup Application (this repo; e.g. https://github.com/owner/k8s-homelab.git)"
  type        = string
  default     = ""
}

variable "argocd_backup_app_target_revision" {
  description = "Git branch or tag for Argo CD backup Application source"
  type        = string
  default     = "HEAD"
}

locals {
  argocd_backup_namespace = "argocd"
  argocd_export_name      = "argocd-export"
  argocd_export_secret    = "argocd-backup-s3"
}

# Namespace for Argo CD backup/restore resources (so DR can run without Helm creating it)
resource "kubernetes_namespace_v1" "argocd_backup" {
  count = var.argocd_backup_enabled && var.argocd_restore_from_backup ? 1 : 0

  metadata {
    name = local.argocd_backup_namespace
  }
}

# ------------------------------------------------------------------------------
# Secret for backup key and S3 credentials (operator-compatible shape)
# Used by: backup CronJob (upload), operator import (read from S3 during DR)
# ------------------------------------------------------------------------------
resource "kubernetes_secret_v1" "argocd_backup_s3" {
  count = var.argocd_backup_enabled ? 1 : 0

  metadata {
    name      = local.argocd_export_secret
    namespace = local.argocd_backup_namespace
  }

  data = merge(
    {
      "backup.key"            = var.argocd_backup_encryption_key != "" ? var.argocd_backup_encryption_key : base64encode(random_password.argocd_backup_key[0].result)
      "aws.bucket.name"       = base64encode(var.argocd_backup_s3_bucket)
      "aws.bucket.region"     = base64encode(var.argocd_backup_s3_region)
      "aws.access.key.id"     = base64encode(var.argocd_backup_s3_access_key)
      "aws.secret.access.key" = base64encode(var.argocd_backup_s3_secret_key)
    },
    var.argocd_backup_s3_endpoint != "" ? { "aws.endpoint" = base64encode(var.argocd_backup_s3_endpoint) } : {}
  )

  depends_on = [kubernetes_namespace_v1.argocd_backup]
}

# Generate a backup encryption key if not provided (for backup Job; user must save and use same key for restore)
resource "random_password" "argocd_backup_key" {
  count = var.argocd_backup_enabled && length(var.argocd_backup_encryption_key) == 0 ? 1 : 0

  length  = 32
  special = false
}

# ------------------------------------------------------------------------------
# Argo CD Application: syncs CronJob and Job from argocd/argocd-backup/ in Git.
# Secret argocd-backup-s3 must exist before sync (Terraform creates it).
# ------------------------------------------------------------------------------
resource "kubernetes_manifest" "argocd_backup_application" {
  count = var.argocd_backup_enabled && var.argocd_enabled && !var.argocd_restore_from_backup && var.argocd_backup_app_repo_url != "" ? 1 : 0

  manifest = {
    apiVersion = "argoproj.io/v1alpha1"
    kind       = "Application"
    metadata = {
      name      = "argocd-backup"
      namespace = local.argocd_backup_namespace
    }
    spec = {
      project = "default"
      source = {
        repoURL        = var.argocd_backup_app_repo_url
        targetRevision = var.argocd_backup_app_target_revision
        path           = "argocd/argocd-backup"
      }
      destination = {
        server    = "https://kubernetes.default.svc"
        namespace = local.argocd_backup_namespace
      }
      syncPolicy = {
        automated = {
          prune    = true
          selfHeal = true
        }
      }
    }
  }

  depends_on = [
    kubernetes_secret_v1.argocd_backup_s3,
    kubernetes_namespace_v1.argocd_backup
  ]
}

# ------------------------------------------------------------------------------
# ArgoCDExport (storage-only): describes where the backup lives in S3.
# No spec.argocd => no export Job; used only as import source during DR.
# ------------------------------------------------------------------------------
# resource "kubernetes_manifest" "argocd_export" {
#   count = var.argocd_backup_enabled ? 1 : 0

#   manifest = {
#     apiVersion = "argoproj.io/v1alpha1"
#     kind       = "ArgoCDExport"
#     metadata = {
#       name      = local.argocd_export_name
#       namespace = local.argocd_backup_namespace
#     }
#     spec = {
#       storage = {
#         backend    = "aws"
#         secretName = kubernetes_secret_v1.argocd_backup_s3[0].metadata[0].name
#       }
#     }
#   }

#   depends_on = [
#     null_resource.argocd_operator,
#     kubernetes_secret_v1.argocd_backup_s3
#   ]
# }

# ------------------------------------------------------------------------------
# ArgoCD CR with spec.import (only when restoring from backup)
# Operator deploys Argo CD and runs import init-container from S3.
# After restore, set argocd_restore_from_backup = false and re-apply.
# ------------------------------------------------------------------------------
# resource "kubernetes_manifest" "argocd_restore" {
#   count = var.argocd_backup_enabled && var.argocd_restore_from_backup ? 1 : 0

#   manifest = {
#     apiVersion = "argoproj.io/v1beta1"
#     kind       = "ArgoCD"
#     metadata = {
#       name      = "argocd"
#       namespace = local.argocd_backup_namespace
#     }
#     spec = {
#       import = {
#         name      = local.argocd_export_name
#         namespace = local.argocd_backup_namespace
#       }
#       server = {
#         insecure = true
#       }
#       controller = {
#         replicas = 1
#       }
#       repo = {
#         replicas = 1
#       }
#     }
#   }

#   depends_on = [
#     null_resource.argocd_operator,
#     kubernetes_manifest.argocd_export
#   ]
# }

# Output the generated backup key when not provided (user must store for DR)
output "argocd_backup_encryption_key" {
  description = "Generated Argo CD backup encryption key (base64). Set argocd_backup_encryption_key in tfvars for restore."
  value       = var.argocd_backup_enabled && var.argocd_backup_encryption_key == "" ? base64encode(random_password.argocd_backup_key[0].result) : null
  sensitive   = true
}
