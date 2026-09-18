# Argo CD backup bootstrap Secret (ADR-003)
# - Argo CD Helm: argocd.tf
# - CronJob/Job workloads: Git → ApplicationSet app-argocd-backup (argocd/argocd-backup/)
# - Terraform owns only the S3 + encryption Secret apps need before sync

locals {
  argocd_backup_namespace = "argocd"
  argocd_export_secret    = "argocd-backup-s3"
}

# ------------------------------------------------------------------------------
# Secret for backup key and S3 credentials
# Used by: argocd-backup CronJob/Job (upload); keep for DR restore tooling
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

# Generate a backup encryption key if not provided (user must save and use same key for restore)
resource "random_password" "argocd_backup_key" {
  count = var.argocd_backup_enabled && length(var.argocd_backup_encryption_key) == 0 ? 1 : 0

  length  = 32
  special = false
}

output "argocd_backup_encryption_key" {
  description = "Generated Argo CD backup encryption key (base64). Set argocd_backup_encryption_key in tfvars for restore."
  value       = var.argocd_backup_enabled && var.argocd_backup_encryption_key == "" ? base64encode(random_password.argocd_backup_key[0].result) : null
  sensitive   = true
}
