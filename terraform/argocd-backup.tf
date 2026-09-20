# Argo CD backup (platform — Terraform only)
# - Secret argocd-backup-s3 + RBAC + CronJob when argocd_backup_enabled
# - Not owned by Argo ApplicationSet (do not re-add app-argocd-backup to features.yaml)
# One-off run (no one-shot Job in TF):
#   kubectl create job -n argocd argocd-backup-manual --from=cronjob/argocd-backup

locals {
  argocd_backup_namespace = "argocd"
  argocd_export_secret    = "argocd-backup-s3"
  argocd_backup_sa        = "argocd-backup"
  argocd_backup_role      = "argocd-backup-export"
}

# ------------------------------------------------------------------------------
# Secret for backup key and S3 credentials (base64-wrapped values; Job does base64 -d)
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

# ------------------------------------------------------------------------------
# RBAC for CronJob (argocd admin export)
# ------------------------------------------------------------------------------
resource "kubernetes_service_account_v1" "argocd_backup" {
  count = var.argocd_backup_enabled ? 1 : 0

  metadata {
    name      = local.argocd_backup_sa
    namespace = local.argocd_backup_namespace
  }

  depends_on = [kubernetes_namespace_v1.argocd_backup]
}

resource "kubernetes_role_v1" "argocd_backup_export" {
  count = var.argocd_backup_enabled ? 1 : 0

  metadata {
    name      = local.argocd_backup_role
    namespace = local.argocd_backup_namespace
  }

  rule {
    api_groups = [""]
    resources  = ["configmaps", "secrets"]
    verbs      = ["get", "list"]
  }

  rule {
    api_groups = ["argoproj.io"]
    resources  = ["applications", "applicationsets", "appprojects"]
    verbs      = ["get", "list"]
  }

  depends_on = [kubernetes_namespace_v1.argocd_backup]
}

resource "kubernetes_role_binding_v1" "argocd_backup_export" {
  count = var.argocd_backup_enabled ? 1 : 0

  metadata {
    name      = local.argocd_backup_role
    namespace = local.argocd_backup_namespace
  }

  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "Role"
    name      = kubernetes_role_v1.argocd_backup_export[0].metadata[0].name
  }

  subject {
    kind      = "ServiceAccount"
    name      = kubernetes_service_account_v1.argocd_backup[0].metadata[0].name
    namespace = local.argocd_backup_namespace
  }
}

# ------------------------------------------------------------------------------
# Nightly export + S3 upload CronJob
# ------------------------------------------------------------------------------
resource "kubernetes_cron_job_v1" "argocd_backup" {
  count = var.argocd_backup_enabled ? 1 : 0

  metadata {
    name      = "argocd-backup"
    namespace = local.argocd_backup_namespace
  }

  spec {
    schedule                      = "0 2 * * *"
    successful_jobs_history_limit = 3
    failed_jobs_history_limit     = 3

    job_template {
      metadata {}
      spec {
        template {
          metadata {}
          spec {
            service_account_name = kubernetes_service_account_v1.argocd_backup[0].metadata[0].name
            restart_policy       = "OnFailure"

            init_container {
              name  = "backup"
              image = "quay.io/argoproj/argocd:latest"
              command = [
                "/bin/sh",
                "-c",
                <<-EOT
                  set -e
                  argocd admin export -n $ARGOCD_NAMESPACE > /backup-data/backup.yaml
                  echo "ArgoCD backup completed successfully and saved to /backup-data/backup.yaml"
                EOT
              ]

              env {
                name = "ARGOCD_NAMESPACE"
                value_from {
                  field_ref {
                    field_path = "metadata.namespace"
                  }
                }
              }

              volume_mount {
                name       = "backup-secret"
                mount_path = "/etc/backup"
                read_only  = true
              }

              volume_mount {
                name       = "backup-data"
                mount_path = "/backup-data"
              }

              resources {
                requests = {
                  cpu    = "200m"
                  memory = "256Mi"
                }
                limits = {
                  cpu    = "200m"
                  memory = "256Mi"
                }
              }
            }

            container {
              name  = "upload"
              image = "amazon/aws-cli:latest"
              command = [
                "/bin/sh",
                "-c",
                <<-EOT
                  set -e
                  export AWS_ENDPOINT_URL=$(cat /etc/backup/aws.endpoint | base64 -d)
                  export AWS_ACCESS_KEY_ID=$(cat /etc/backup/aws.access.key.id | base64 -d)
                  export AWS_SECRET_ACCESS_KEY=$(cat /etc/backup/aws.secret.access.key | base64 -d)
                  export AWS_DEFAULT_REGION=$(cat /etc/backup/aws.bucket.region | base64 -d)
                  export BUCKET=$(cat /etc/backup/aws.bucket.name | base64 -d)
                  export DATE_FOLDER=$(date +%Y-%m-%d-%H-%M-%S)
                  export LATEST_FOLDER=latest
                  echo "Uploading backup to s3://$${BUCKET}/$${DATE_FOLDER}/argocd-backup.yaml"
                  aws s3 cp /backup-data/backup.yaml "s3://$${BUCKET}/$${DATE_FOLDER}/argocd-backup.yaml"
                  echo "Uploading latest to s3://$${BUCKET}/$${LATEST_FOLDER}/argocd-backup.yaml"
                  aws s3 cp /backup-data/backup.yaml "s3://$${BUCKET}/$${LATEST_FOLDER}/argocd-backup.yaml"
                  echo "Backup uploaded successfully."
                EOT
              ]

              volume_mount {
                name       = "backup-secret"
                mount_path = "/etc/backup"
                read_only  = true
              }

              volume_mount {
                name       = "backup-data"
                mount_path = "/backup-data"
                read_only  = true
              }

              resources {
                requests = {
                  cpu    = "200m"
                  memory = "256Mi"
                }
                limits = {
                  cpu    = "200m"
                  memory = "256Mi"
                }
              }
            }

            volume {
              name = "backup-secret"
              secret {
                secret_name = kubernetes_secret_v1.argocd_backup_s3[0].metadata[0].name
              }
            }

            volume {
              name = "backup-data"
              empty_dir {}
            }
          }
        }
      }
    }
  }

  depends_on = [
    kubernetes_secret_v1.argocd_backup_s3,
    kubernetes_role_binding_v1.argocd_backup_export,
  ]
}
