---
name: PostgreSQL CloudNativePG Deployment
overview: Deploy PostgreSQL using the CloudNativePG operator with Longhorn storage, Tailscale private network access, and automated S3 backups via Longhorn recurring jobs.
todos:
  - id: create-postgresql-tf
    content: Create postgresql.tf with CloudNativePG operator, cluster, secrets, and Tailscale service
    status: completed
  - id: add-variables
    content: Add postgresql_storage_size, postgresql_database_name, and S3 backup variables to variables.tf
    status: completed
  - id: add-outputs
    content: Add terraform outputs for PostgreSQL credentials
    status: completed
  - id: update-longhorn-tf
    content: Update longhorn.tf with S3 backup target configuration
    status: completed
  - id: create-backup-resources
    content: Create conditional S3 credentials secret and RecurringJob for PostgreSQL backups (enabled via longhorn_backup_enabled variable)
    status: completed
  - id: update-todo
    content: Mark TODO.md items as complete (PostgreSQL deployment and S3 backup)
    status: completed
---

# PostgreSQL Deployment via CloudNativePG with Longhorn and Tailscale

## Architecture Overview

```mermaid
flowchart TB
    subgraph tailnet [Tailscale Network]
        client[Client Apps]
    end
    
    subgraph k8s [Kubernetes Cluster]
        subgraph cnpg_ns [cnpg-system namespace]
            operator[CloudNativePG Operator]
        end
        
        subgraph pg_ns [postgresql namespace]
            cluster[PostgreSQL Cluster CR]
            primary[Primary Pod]
            svc_rw[postgresql-rw Service]
            svc_ro[postgresql-ro Service]
            pvc[Longhorn PVC 10Gi]
        end
        
        subgraph ts_ns [tailscale-system]
            ts_op[Tailscale Operator]
        end
    end
    
    operator -->|manages| cluster
    cluster -->|creates| primary
    cluster -->|creates| svc_rw
    cluster -->|creates| svc_ro
    primary -->|uses| pvc
    client -->|port 5432| svc_rw
    ts_op -->|exposes| svc_rw
```

## Implementation Steps

### 1. Create PostgreSQL Terraform File

Create a new file `postgresql.tf` following the existing patterns in the codebase.

### 2. Deploy CloudNativePG Operator

Deploy the operator Helm chart to the `cnpg-system` namespace. Per [terraform-k8s.mdc](.cursor/rules/terraform-k8s.mdc), let Helm create the namespace:

```hcl
resource "helm_release" "cloudnative_pg" {
  name             = "cloudnative-pg"
  repository       = "https://cloudnative-pg.github.io/charts"
  chart            = "cloudnative-pg"
  namespace        = "cnpg-system"
  create_namespace = true
}
```

### 3. Create PostgreSQL Namespace (Exception Case)

Per [terraform-k8s.mdc](.cursor/rules/terraform-k8s.mdc), namespaces should normally be created by Helm. However, this is an **exception case** because we're deploying raw Kubernetes secrets that must exist *before* the cluster Helm chart runs (CloudNativePG references secrets by name during bootstrap).

```hcl
resource "kubernetes_namespace_v1" "postgresql" {
  metadata {
    name = "postgresql"
  }
}
```

### 4. Generate Secure Credentials

Use the `random` provider (already configured in [providers.tf](providers.tf)) to generate secure passwords:

```hcl
resource "random_password" "postgresql_superuser" {
  length  = 32
  special = true
}

resource "random_password" "postgresql_app_user" {
  length  = 24
  special = false
}
```

### 5. Create Kubernetes Secrets for PostgreSQL Credentials

CloudNativePG requires credentials in Kubernetes secrets with specific format. These must exist before the cluster Helm chart is deployed:

```hcl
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
```

### 6. Deploy PostgreSQL Cluster via Helm

Use the CloudNativePG cluster Helm chart with Longhorn storage. Note: `create_namespace` is not used here since the namespace is created separately (see exception in step 3):

```hcl
resource "helm_release" "postgresql_cluster" {
  name       = "postgresql"
  repository = "https://cloudnative-pg.github.io/charts"
  chart      = "cluster"
  namespace  = kubernetes_namespace_v1.postgresql.metadata[0].name

  values = [yamlencode({
    name = "postgresql"
    instances = 1  # Single instance for homelab
    
    storage = {
      size         = var.postgresql_storage_size
      storageClass = "longhorn"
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
```

### 7. Expose PostgreSQL via Tailscale

For TCP services like PostgreSQL, use a Tailscale-annotated LoadBalancer service instead of Ingress:

```hcl
resource "kubernetes_service_v1" "postgresql_tailscale" {
  metadata {
    name      = "postgresql-tailscale"
    namespace = kubernetes_namespace_v1.postgresql.metadata[0].name
    annotations = {
      "tailscale.com/expose" = "true"
      "tailscale.com/hostname" = "postgresql"
    }
  }

  spec {
    type = "LoadBalancer"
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
```

### 8. Add Variables

Add new variables to [variables.tf](variables.tf):

```hcl
variable "postgresql_storage_size" {
  description = "Size of the PostgreSQL data PVC"
  type        = string
  default     = "10Gi"
}

variable "postgresql_database_name" {
  description = "Name of the default database to create"
  type        = string
  default     = "app"
}
```

## File Structure

- [postgresql.tf](postgresql.tf) - New file with all PostgreSQL resources
- [variables.tf](variables.tf) - Add PostgreSQL variables

## Connection Details

After deployment, PostgreSQL will be accessible at:

- **Host**: `postgresql.<tailnet>.ts.net` (from Tailscale network)
- **Port**: `5432`
- **Database**: `app`
- **User**: `app` (application user) or `postgres` (superuser)
- **Password**: Stored in Kubernetes secrets, retrievable via `terraform output`

## Terraform Outputs

Add outputs to retrieve connection information:

```hcl
output "postgresql_app_password" {
  value     = random_password.postgresql_app_user.result
  sensitive = true
}

output "postgresql_superuser_password" {
  value     = random_password.postgresql_superuser.result
  sensitive = true
}
```

## Dependencies

```mermaid
flowchart LR
    subgraph operator_ns [cnpg-system - Helm creates namespace]
        operator[helm_release.cloudnative_pg]
    end
    
    subgraph pg_ns [postgresql - Exception: Terraform creates namespace]
        ns[kubernetes_namespace_v1.postgresql] --> secrets[kubernetes_secret_v1]
        secrets --> cluster[helm_release.postgresql_cluster]
        cluster --> tailscale_svc[kubernetes_service_v1.postgresql_tailscale]
    end
    
    longhorn[helm_release.longhorn] --> cluster
    operator --> cluster
    ts_op[helm_release.tailscale_operator] --> tailscale_svc
    s3_secret[kubernetes_secret_v1.longhorn_s3] --> longhorn
    longhorn --> recurring_job[RecurringJob]
```

**Note**: The `postgresql` namespace is created via Terraform (not Helm) because Kubernetes secrets must exist before the cluster Helm chart runs. This is documented as an exception per [terraform-k8s.mdc](.cursor/rules/terraform-k8s.mdc).

---

## Longhorn S3 Backup Configuration

### Backup Architecture

```mermaid
flowchart LR
    subgraph k8s [Kubernetes Cluster]
        subgraph lh_ns [longhorn-system]
            longhorn[Longhorn]
            recurring[RecurringJob Daily]
            s3_creds[S3 Credentials Secret]
        end
        
        subgraph pg_ns [postgresql namespace]
            pvc[PostgreSQL PVC]
        end
    end
    
    subgraph s3 [S3 Storage]
        bucket[Backup Bucket]
    end
    
    recurring -->|triggers| longhorn
    longhorn -->|backs up| pvc
    longhorn -->|uploads to| bucket
    s3_creds -->|authenticates| longhorn
```

### 9. Create S3 Credentials Secret (Conditional)

Create a secret in the `longhorn-system` namespace with S3 credentials. This resource is only created when `longhorn_backup_enabled = true`:

```hcl
resource "kubernetes_secret_v1" "longhorn_s3_backup" {
  count = var.longhorn_backup_enabled ? 1 : 0

  metadata {
    name      = "longhorn-s3-backup"
    namespace = "longhorn-system"
  }

  data = {
    AWS_ACCESS_KEY_ID     = var.longhorn_backup_s3_access_key
    AWS_SECRET_ACCESS_KEY = var.longhorn_backup_s3_secret_key
    AWS_ENDPOINTS         = var.longhorn_backup_s3_endpoint
  }

  depends_on = [helm_release.longhorn]
}
```

### 10. Update Longhorn Helm Release with Backup Target (Conditional)

Add backup target settings to the existing [longhorn.tf](longhorn.tf) using dynamic blocks for conditional configuration:

```hcl
resource "helm_release" "longhorn" {
  # ... existing configuration ...

  # Existing set blocks remain unchanged
  set = [
    # ... existing settings ...
  ]

  # Conditionally add backup settings when enabled
  dynamic "set" {
    for_each = var.longhorn_backup_enabled ? [1] : []
    content {
      name  = "defaultSettings.backupTarget"
      value = "s3://${var.longhorn_backup_s3_bucket}@${var.longhorn_backup_s3_region}/"
    }
  }

  dynamic "set" {
    for_each = var.longhorn_backup_enabled ? [1] : []
    content {
      name  = "defaultSettings.backupTargetCredentialSecret"
      value = kubernetes_secret_v1.longhorn_s3_backup[0].metadata[0].name
    }
  }
}
```

### 11. Create Longhorn RecurringJob for PostgreSQL Backups (Conditional)

Use `kubernetes_manifest` to create a RecurringJob that runs daily backups. Only created when `longhorn_backup_enabled = true`:

```hcl
resource "kubernetes_manifest" "postgresql_backup_job" {
  count = var.longhorn_backup_enabled ? 1 : 0

  manifest = {
    apiVersion = "longhorn.io/v1beta2"
    kind       = "RecurringJob"
    metadata = {
      name      = "postgresql-daily-backup"
      namespace = "longhorn-system"
    }
    spec = {
      name        = "postgresql-daily-backup"
      task        = "backup"
      cron        = "0 2 * * *"  # Daily at 2 AM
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
```

### 12. Label PostgreSQL Volume for Backup (Conditional)

Add the recurring job labels to the PostgreSQL cluster storage configuration only when backups are enabled:

```hcl
# In the postgresql_cluster helm_release values, use conditional labels:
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
```

### 13. Add S3 Backup Variables

Add to [variables.tf](variables.tf):

```hcl
variable "longhorn_backup_enabled" {
  description = "Enable S3 backup for Longhorn volumes"
  type        = bool
  default     = false
}

variable "longhorn_backup_s3_endpoint" {
  description = "S3 endpoint URL for Longhorn backups (e.g., https://s3.us-east-1.amazonaws.com)"
  type        = string
  default     = ""
}

variable "longhorn_backup_s3_bucket" {
  description = "S3 bucket name for Longhorn backups"
  type        = string
  default     = ""
}

variable "longhorn_backup_s3_region" {
  description = "S3 region for Longhorn backups"
  type        = string
  default     = "us-east-1"
}

variable "longhorn_backup_s3_access_key" {
  description = "S3 access key for Longhorn backups"
  type        = string
  sensitive   = true
  default     = ""
}

variable "longhorn_backup_s3_secret_key" {
  description = "S3 secret key for Longhorn backups"
  type        = string
  sensitive   = true
  default     = ""
}
```

## Updated File Structure

- [postgresql.tf](postgresql.tf) - New file with PostgreSQL resources and backup job
- [longhorn.tf](longhorn.tf) - Updated with S3 backup target and credentials secret
- [variables.tf](variables.tf) - Add PostgreSQL and S3 backup variables

## Backup Configuration

Backups are **disabled by default**. To enable:

```hcl
# In terraform.tfvars:
longhorn_backup_enabled       = true
longhorn_backup_s3_endpoint   = "https://s3.us-east-1.amazonaws.com"
longhorn_backup_s3_bucket     = "my-backup-bucket"
longhorn_backup_s3_region     = "us-east-1"
longhorn_backup_s3_access_key = "AKIA..."
longhorn_backup_s3_secret_key = "..."
```

When enabled:

- **Frequency**: Daily at 2:00 AM UTC
- **Retention**: 7 backups (1 week of history)
- **Target**: S3-compatible storage

## Restoring from Backup

To restore a PostgreSQL volume from backup:

1. Navigate to Longhorn UI (accessible via Tailscale at `https://longhorn.<tailnet>.ts.net`)
2. Go to Backup > select the PostgreSQL volume backup
3. Click "Restore" to create a new volume from the backup
4. Update the PostgreSQL cluster to use the restored volume