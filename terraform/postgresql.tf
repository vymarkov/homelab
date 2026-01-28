# PostgreSQL deployment using CloudNativePG operator
# Uses Longhorn storage and Tailscale for private network access
# Backup to S3 is optional and controlled via longhorn_backup_enabled variable

# CloudNativePG Operator - manages PostgreSQL clusters
# Per terraform-k8s.mdc, let Helm create the namespace
resource "helm_release" "cloudnative_pg" {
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
  metadata {
    name = "postgresql"
  }
}

# Generate secure password for PostgreSQL superuser
resource "random_password" "postgresql_superuser" {
  length  = 32
  special = true
}

# Generate secure password for PostgreSQL app user
resource "random_password" "postgresql_app_user" {
  length  = 24
  special = false
}

# Kubernetes secret for PostgreSQL superuser credentials
# CloudNativePG requires credentials in secrets with specific format
resource "kubernetes_secret_v1" "postgresql_superuser" {
  metadata {
    name      = "postgresql-superuser"
    namespace = kubernetes_namespace_v1.postgresql.metadata[0].name
  }
  data = {
    username = "postgres"
    password = random_password.postgresql_superuser.result
  }
}

# Kubernetes secret for PostgreSQL app user credentials
resource "kubernetes_secret_v1" "postgresql_app" {
  metadata {
    name      = "postgresql-app"
    namespace = kubernetes_namespace_v1.postgresql.metadata[0].name
  }
  data = {
    username = "app"
    password = random_password.postgresql_app_user.result
  }
}

# PostgreSQL Cluster using CloudNativePG cluster Helm chart
# Note: create_namespace is not used since namespace is created separately (exception case)
resource "helm_release" "postgresql_cluster" {
  name       = "postgresql"
  repository = "https://cloudnative-pg.github.io/charts"
  chart      = "cluster"
  namespace  = kubernetes_namespace_v1.postgresql.metadata[0].name

  values = [yamlencode({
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
      name = kubernetes_secret_v1.postgresql_superuser.metadata[0].name
    }

    bootstrap = {
      initdb = {
        database = var.postgresql_database_name
        owner    = "app"
        secret = {
          name = kubernetes_secret_v1.postgresql_app.metadata[0].name
        }
      }
    }
  })]

  depends_on = [
    helm_release.cloudnative_pg,
    helm_release.longhorn,
    kubernetes_secret_v1.postgresql_superuser,
    kubernetes_secret_v1.postgresql_app
  ]
}

# Tailscale LoadBalancer service to expose PostgreSQL on private Tailnet
# For TCP services, use LoadBalancer with tailscale class instead of Ingress
resource "kubernetes_service_v1" "postgresql_tailscale" {
  metadata {
    name      = "postgresql-tailscale"
    namespace = kubernetes_namespace_v1.postgresql.metadata[0].name
    annotations = {
      "tailscale.com/expose"   = "true"
      "tailscale.com/hostname" = "postgresql"
    }
  }

  spec {
    type                = "LoadBalancer"
    load_balancer_class = "tailscale"

    selector = {
      "cnpg.io/cluster" = "postgresql"
      "role"            = "primary"
    }

    port {
      port        = 5432
      target_port = 5432
      protocol    = "TCP"
    }
  }

  depends_on = [
    helm_release.postgresql_cluster,
    helm_release.tailscale_operator
  ]
}

# Terraform outputs for PostgreSQL credentials
output "postgresql_app_password" {
  description = "Password for the PostgreSQL app user"
  value       = random_password.postgresql_app_user.result
  sensitive   = true
}

output "postgresql_superuser_password" {
  description = "Password for the PostgreSQL superuser (postgres)"
  value       = random_password.postgresql_superuser.result
  sensitive   = true
}

# Connection URLs for PostgreSQL
# Uses Tailscale hostname for access via private tailnet
output "postgresql_app_url" {
  description = "PostgreSQL connection URL for the app user (via Tailscale)"
  value       = "postgresql://app:${urlencode(random_password.postgresql_app_user.result)}@postgresql:5432/${var.postgresql_database_name}"
  sensitive   = true
}

output "postgresql_superuser_url" {
  description = "PostgreSQL connection URL for the superuser (via Tailscale)"
  value       = "postgresql://postgres:${urlencode(random_password.postgresql_superuser.result)}@postgresql:5432/${var.postgresql_database_name}"
  sensitive   = true
}
