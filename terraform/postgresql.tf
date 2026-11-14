# PostgreSQL deployment using CloudNativePG operator
# Uses the cluster default StorageClass (local-path on k3s) and Tailscale
# Backup to S3 is optional and controlled via postgresql_backup_enabled

# CloudNativePG operator Helm release lives in Argo CD
# (argocd/config/features.yaml → platform-cnpg-operator). Do not reintroduce
# helm_release.cloudnative_pg here — dual ownership with GitOps.

locals {
  postgresql_backup_garage_bucket = "cnpg"
  postgresql_backup_use_garage    = var.object_storage_enabled && var.postgresql_backup_enabled
  postgresql_backup_endpoint = (
    var.postgresql_backup_s3_endpoint != ""
    ? var.postgresql_backup_s3_endpoint
    : (local.postgresql_backup_use_garage ? local.object_storage_endpoint : "")
  )
  postgresql_backup_bucket = (
    var.postgresql_backup_s3_bucket != ""
    ? var.postgresql_backup_s3_bucket
    : (local.postgresql_backup_use_garage ? local.postgresql_backup_garage_bucket : "")
  )
  postgresql_backup_access_key = (
    var.postgresql_backup_s3_access_key != ""
    ? var.postgresql_backup_s3_access_key
    : (local.postgresql_backup_use_garage ? local.object_storage_access_key_id : "")
  )
  postgresql_backup_secret_key = (
    var.postgresql_backup_s3_secret_key != ""
    ? var.postgresql_backup_s3_secret_key
    : (local.postgresql_backup_use_garage ? local.object_storage_secret_access_key : "")
  )
  postgresql_backup_destination_path = (
    var.postgresql_backup_s3_destination_path != ""
    ? var.postgresql_backup_s3_destination_path
    : (local.postgresql_backup_bucket != "" ? "s3://${local.postgresql_backup_bucket}" : "")
  )
  # Match barman layout used by DR host-Garage path s3://cnpg/cluster/postgresql.
  postgresql_backup_s3_path = (
    strcontains(local.postgresql_backup_destination_path, "cluster/postgresql")
    ? "/cluster/postgresql"
    : "/"
  )
  postgresql_restore_destination_path = (
    var.postgresql_restore_destination_path != ""
    ? var.postgresql_restore_destination_path
    : local.postgresql_backup_destination_path
  )
  postgresql_restore_s3_path = (
    strcontains(local.postgresql_restore_destination_path, "cluster/postgresql")
    ? "/cluster/postgresql"
    : "/"
  )
  # Seed S3 creds for backups and for object-store recovery (same host Garage).
  postgresql_backup_secret_enabled = (
    (var.postgresql_backup_enabled || var.postgresql_restore_from_object_store)
    && local.postgresql_backup_bucket != ""
  )
  # Consistent object type for both sides of ternaries (Terraform requirement).
  # Match values-dr-host-s3: no SSE (Garage), reuse TF Secret postgresql-s3-backup.
  postgresql_backups_helm = {
    enabled         = local.postgresql_backup_secret_enabled && !var.postgresql_restore_from_object_store
    method          = "barmanObjectStore"
    provider        = "s3"
    retentionPolicy = "7d"
    endpointURL     = local.postgresql_backup_endpoint
    destinationPath = local.postgresql_backup_destination_path
    s3 = {
      bucket             = local.postgresql_backup_bucket
      path               = local.postgresql_backup_s3_path
      region             = "garage"
      inheritFromIAMRole = false
    }
    wal = {
      compression = "gzip"
      encryption  = ""
    }
    data = {
      compression = "gzip"
      encryption  = ""
    }
    secret = {
      create = false
      name   = "postgresql-s3-backup"
    }
    scheduledBackups = local.postgresql_backup_secret_enabled && !var.postgresql_restore_from_object_store ? [{
      name                 = "daily-backup"
      schedule             = "0 0 0 * * *"
      backupOwnerReference = "self"
      method               = "barmanObjectStore"
    }] : []
  }
  postgresql_cluster_env = [
    { name = "AWS_DEFAULT_REGION", value = "garage" },
    { name = "AWS_REGION", value = "garage" },
  ]
  # Chart 0.8.1 values encoded as YAML strings so restore vs standalone
  # object shapes do not fight Terraform's ternary type checker.
  # Atuin roles/databases stay GitOps-owned (need Secret postgresql-atuin-role).
  postgresql_cluster_helm_values_yaml = (
    var.postgresql_restore_from_object_store
    ? yamlencode({
      fullnameOverride = "postgresql"
      type             = "postgresql"
      mode             = "recovery"
      backups          = local.postgresql_backups_helm
      recovery = {
        method          = "object_store"
        clusterName     = var.postgresql_restore_cluster_name
        database        = var.postgresql_database_name
        owner           = "app"
        provider        = "s3"
        destinationPath = local.postgresql_restore_destination_path
        endpointURL     = local.postgresql_backup_endpoint
        s3 = {
          bucket             = local.postgresql_backup_bucket
          path               = local.postgresql_restore_s3_path
          region             = "garage"
          inheritFromIAMRole = false
        }
        secret = {
          create = false
          name   = "postgresql-s3-backup"
        }
      }
      cluster = {
        instances             = 1
        enableSuperuserAccess = true
        superuserSecret       = "postgresql-superuser"
        storage = {
          size         = var.postgresql_storage_size
          storageClass = "local-path"
        }
        env = local.postgresql_cluster_env
      }
    })
    : yamlencode({
      fullnameOverride = "postgresql"
      type             = "postgresql"
      mode             = "standalone"
      backups          = local.postgresql_backups_helm
      cluster = {
        instances             = 1
        enableSuperuserAccess = true
        superuserSecret       = "postgresql-superuser"
        storage = {
          size         = var.postgresql_storage_size
          storageClass = "local-path"
        }
        initdb = {
          database = var.postgresql_database_name
          owner    = "app"
          secret = {
            name = "postgresql-app"
          }
        }
        env = local.postgresql_backup_secret_enabled ? local.postgresql_cluster_env : []
      }
    })
  )
}

check "postgresql_backup_garage_bucket" {
  assert {
    condition     = !local.postgresql_backup_use_garage || contains(var.object_storage_buckets, local.postgresql_backup_garage_bucket)
    error_message = "When Garage backs CNPG, object_storage_buckets must include \"cnpg\"."
  }
}

# PostgreSQL Namespace (Exception Case)
# Per terraform-k8s.mdc, namespaces should normally be created by Helm.
# However, this is an exception because we're deploying raw Kubernetes secrets
# that must exist before the cluster Helm chart runs.
resource "kubernetes_namespace_v1" "postgresql" {
  count = var.cloudnative_pg_enabled || local.postgresql_backup_secret_enabled ? 1 : 0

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

# S3 credentials for GitOps CNPG Cluster (or TF helm_release when enabled).
# Not created on prod when bucket/endpoint are empty (cloudnative_pg_enabled false).
resource "kubernetes_secret_v1" "postgresql_s3_backup" {
  count = local.postgresql_backup_secret_enabled ? 1 : 0

  metadata {
    name      = "postgresql-s3-backup"
    namespace = kubernetes_namespace_v1.postgresql[0].metadata[0].name
  }

  data = {
    ACCESS_KEY_ID     = local.postgresql_backup_access_key
    ACCESS_SECRET_KEY = local.postgresql_backup_secret_key
    SECRET_ACCESS_KEY = local.postgresql_backup_secret_key
  }
}

# Atuin role password Secret is GitOps-managed (SopsSecret → Secret
# postgresql-atuin-role in namespace postgresql). See argocd/atuin/*.enc.yaml.
# Do not mint random_password here — single writer is the SopsSecret (ADR-005).

# PostgreSQL Cluster using CloudNativePG cluster Helm chart.
# When Argo owns the Cluster (features.yaml → platform-cnpg-cluster-helm,
# values in argocd/platform/cnpg-cluster/), keep cloudnative_pg_enabled=false.
# Note: create_namespace is not used since namespace is created separately (exception case)
resource "helm_release" "postgresql_cluster" {
  count = var.cloudnative_pg_enabled ? 1 : 0

  name       = "postgresql"
  repository = "https://cloudnative-pg.github.io/charts"
  chart      = "cluster"
  version    = "0.8.1"
  namespace  = kubernetes_namespace_v1.postgresql[0].metadata[0].name

  values = [local.postgresql_cluster_helm_values_yaml]

  # Operator CRDs: Argo platform-cnpg-operator; the DR harness waits for that
  # Application to be Healthy before applying the Cluster.
  depends_on = [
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
