# PostgreSQL deployment using CloudNativePG operator
# Uses Longhorn storage and Tailscale for private network access
# Backup to S3 is optional and controlled via longhorn_backup_enabled variable

# CloudNativePG Operator - manages PostgreSQL clusters
# Per terraform-k8s.mdc, let Helm create the namespace
resource "helm_release" "cloudnative_pg" {
  count = var.cloudnative_pg_enabled ? 1 : 0

  name             = "cloudnative-pg"
  repository       = "https://cloudnative-pg.github.io/charts"
  chart            = "cloudnative-pg"
  namespace        = "cnpg-system"
  create_namespace = true
}

# PostgreSQL Namespace (Exception Case)
# Per terraform-k8s.mdc, namespaces should normally be created by Helm.
# However, this is an exception because we're deploying raw Kubernetes secrets
# that must exist before the cluster Helm chart runs.
resource "kubernetes_namespace_v1" "postgresql" {
  count = var.cloudnative_pg_enabled ? 1 : 0

  metadata {
    name = "postgresql"
  }
}

# Generate secure password for PostgreSQL superuser
resource "random_password" "postgresql_superuser" {
  count = var.cloudnative_pg_enabled ? 1 : 0

  length  = 32
  special = true
}

# Generate secure password for PostgreSQL app user
resource "random_password" "postgresql_app_user" {
  count = var.cloudnative_pg_enabled ? 1 : 0

  length  = 24
  special = false
}

# Kubernetes secret for PostgreSQL superuser credentials
# CloudNativePG requires credentials in secrets with specific format
resource "kubernetes_secret_v1" "postgresql_superuser" {
  count = var.cloudnative_pg_enabled ? 1 : 0

  metadata {
    name      = "postgresql-superuser"
    namespace = kubernetes_namespace_v1.postgresql[0].metadata[0].name
  }
  data = {
    username = "postgres"
    password = random_password.postgresql_superuser[0].result
  }
}

# Kubernetes secret for PostgreSQL app user credentials
resource "kubernetes_secret_v1" "postgresql_app" {
  count = var.cloudnative_pg_enabled ? 1 : 0

  metadata {
    name      = "postgresql-app"
    namespace = kubernetes_namespace_v1.postgresql[0].metadata[0].name
  }
  data = {
    username = "app"
    password = random_password.postgresql_app_user[0].result
  }
}

# S3 credentials secret for PostgreSQL CNPG backups (conditional)
# Only created when cloudnative_pg_enabled and postgresql_backup_enabled = true
resource "kubernetes_secret_v1" "postgresql_s3_backup" {
  count = var.cloudnative_pg_enabled && var.postgresql_backup_enabled ? 1 : 0

  metadata {
    name      = "postgresql-s3-backup"
    namespace = kubernetes_namespace_v1.postgresql[0].metadata[0].name
  }

  data = {
    ACCESS_KEY_ID     = var.postgresql_backup_s3_access_key
    SECRET_ACCESS_KEY = var.postgresql_backup_s3_secret_key
  }
}

# Generate secure password for PostgreSQL app user
resource "random_password" "postgresql_atuin_user" {
  count = var.cloudnative_pg_enabled ? 1 : 0

  length  = 24
  special = false
}

# PostgreSQL Role for application access
resource "kubernetes_secret_v1" "postgresql_atuin_user" {
  count = var.cloudnative_pg_enabled ? 1 : 0

  type = "kubernetes.io/basic-auth"

  metadata {
    name      = "postgresql-atuin-role"
    namespace = kubernetes_namespace_v1.postgresql[0].metadata[0].name

    labels = {
      "cnpg.io/reload" = "true"
    }
  }

  data = {
    username = "atuin"
    password = random_password.postgresql_atuin_user[0].result
  }
}

# PostgreSQL Cluster using CloudNativePG cluster Helm chart
# Note: create_namespace is not used since namespace is created separately (exception case)
resource "helm_release" "postgresql_cluster" {
  count = var.cloudnative_pg_enabled ? 1 : 0

  name       = "postgresql"
  repository = "https://cloudnative-pg.github.io/charts"
  chart      = "cluster"
  version    = "0.5.0"
  namespace  = kubernetes_namespace_v1.postgresql[0].metadata[0].name

  values = [yamlencode(merge({
    name      = "postgresql"
    instances = 1 # Single instance for homelab

    storage = {
      size         = var.postgresql_storage_size
      storageClass = "longhorn"
      pvcTemplate = var.longhorn_backup_enabled ? {
        metadata = {
          labels = {
            "recurring-job.longhorn.io/source"                  = "enabled"
            "recurring-job.longhorn.io/postgresql-daily-backup" = "enabled"
          }
        }
      } : {}
    }

    # Schedule PostgreSQL on nodes where Longhorn is running
    # Nodes must be labeled with: kubectl label node <node-name> longhorn.io/node=true
    affinity = {
      nodeAffinity = {
        requiredDuringSchedulingIgnoredDuringExecution = {
          nodeSelectorTerms = [{
            matchExpressions = [{
              key      = "longhorn.io/node"
              operator = "In"
              values   = ["true"]
            }]
          }]
        }
      }
    }

    superuserSecret = {
      name = kubernetes_secret_v1.postgresql_superuser[0].metadata[0].name
    }

    bootstrap = {
      initdb = {
        database = var.postgresql_database_name
        owner    = "app"
        secret = {
          name = kubernetes_secret_v1.postgresql_app[0].metadata[0].name
        }
      }
    }

    roles = [
      {
        name   = "atuin"
        ensure = "present"
        login  = true
        passwordSecret = {
          name = kubernetes_secret_v1.postgresql_atuin_user[0].metadata[0].name
        }
      }
    ]

    databases = [
      {
        name   = "atuin"
        owner  = "atuin"
        ensure = "present"

        schemas = [
          {
            name   = "public"
            owner  = "atuin"
            ensure = "present"
          }
        ]
      }
    ]

    backups = {
      enabled         = var.postgresql_backup_enabled
      provider        = "s3"
      retentionPolicy = "7d"
      endpointURL     = var.postgresql_backup_s3_endpoint
      destinationPath = "s3://${var.postgresql_backup_s3_bucket}"

      s3 = {
        bucket    = var.postgresql_backup_s3_bucket
        accessKey = var.postgresql_backup_s3_access_key
        secretKey = var.postgresql_backup_s3_secret_key
      }

      scheduledBackups = [{
        name                 = "daily-backup"
        schedule             = "0 0 0 * * *"
        backupOwnerReference = "self"
      }]
    }
  }, {}))]

  depends_on = [
    helm_release.cloudnative_pg,
    helm_release.longhorn,
    kubernetes_secret_v1.postgresql_superuser,
    kubernetes_secret_v1.postgresql_app
  ]
}

# Terraform outputs for PostgreSQL credentials
output "postgresql_app_password" {
  description = "Password for the PostgreSQL app user"
  value       = var.cloudnative_pg_enabled ? random_password.postgresql_app_user[0].result : null
  sensitive   = true
}

output "postgresql_superuser_password" {
  description = "Password for the PostgreSQL superuser (postgres)"
  value       = var.cloudnative_pg_enabled ? random_password.postgresql_superuser[0].result : null
  sensitive   = true
}

# Connection URLs for PostgreSQL
# Uses Tailscale hostname for access via private tailnet
output "postgresql_app_url" {
  description = "PostgreSQL connection URL for the app user (via Tailscale)"
  value       = var.cloudnative_pg_enabled ? "postgresql://app:${urlencode(random_password.postgresql_app_user[0].result)}@postgresql:5432/${var.postgresql_database_name}" : null
  sensitive   = true
}

output "postgresql_superuser_url" {
  description = "PostgreSQL connection URL for the superuser (via Tailscale)"
  value       = var.cloudnative_pg_enabled ? "postgresql://postgres:${urlencode(random_password.postgresql_superuser[0].result)}@postgresql:5432/${var.postgresql_database_name}" : null
  sensitive   = true
}
