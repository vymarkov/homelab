---
name: CNPG Backup CRDs
overview: Add CloudNativePG native backup CRDs (ScheduledBackup and Backup) as plain YAML files in argocd folder, with S3 credentials managed by Terraform.
todos:
  - id: add-variables
    content: Add postgresql_backup_* variables to variables.tf
    status: completed
  - id: add-s3-secret
    content: Add conditional kubernetes_secret_v1.postgresql_s3_backup resource to postgresql.tf
    status: completed
  - id: update-helm-values
    content: Update helm_release.postgresql_cluster with backup stanza in values
    status: completed
  - id: create-argocd-folder
    content: Create argocd/postgresql/ folder structure
    status: completed
  - id: create-scheduled-backup-yaml
    content: Create scheduled-backup.yaml in argocd/postgresql/
    status: completed
  - id: create-backup-yaml
    content: Create backup.yaml template in argocd/postgresql/
    status: completed
---

# CNPG Backup CRDs Implementation

## Architecture

```mermaid
flowchart TB
    subgraph repo [Git Repository]
        subgraph tf [terraform/]
            postgresql_tf[postgresql.tf]
            variables_tf[variables.tf]
        end
        subgraph argo [argocd/postgresql/]
            scheduled_yaml[scheduled-backup.yaml]
            backup_yaml[backup.yaml]
        end
    end
    
    subgraph k8s [Kubernetes Cluster]
        subgraph cnpg_ns [cnpg-system]
            operator[CloudNativePG Operator]
        end
        
        subgraph pg_ns [postgresql namespace]
            cluster[PostgreSQL Cluster]
            scheduled[ScheduledBackup CR]
            backup[Backup CR]
            s3_secret[S3 Credentials Secret]
        end
        
        subgraph lh_ns [longhorn-system]
            longhorn[Longhorn]
            recurring[RecurringJob]
        end
        
        argocd[ArgoCD]
    end
    
    subgraph s3 [S3 Storage]
        pg_bucket[PostgreSQL Backups Bucket]
        lh_bucket[Longhorn Backups Bucket]
    end
    
    postgresql_tf -->|Terraform| s3_secret
    postgresql_tf -->|Terraform| cluster
    scheduled_yaml -->|ArgoCD| scheduled
    backup_yaml -->|ArgoCD| backup
    argocd -->|syncs| argo
    operator -->|manages| scheduled
    operator -->|manages| backup
    scheduled -->|triggers| cluster
    cluster -->|pg_basebackup + WAL| pg_bucket
    s3_secret -->|authenticates| cluster
    longhorn -->|storage snapshots| lh_bucket
```

## Approach

- **Terraform manages**: S3 credentials secret, Helm chart values for backup configuration
- **ArgoCD manages**: ScheduledBackup and Backup CRDs via plain YAML files

## Key Changes

### 1. Update Helm Values for Cluster Backup Configuration (Terraform)

Modify the `helm_release.postgresql_cluster` in [postgresql.tf](../postgresql.tf) to include the backup stanza pointing to S3. CNPG requires the cluster to be configured with backup destination before ScheduledBackup can work.

Add to the `values` block:

```hcl
backup = var.postgresql_backup_enabled ? {
  barmanObjectStore = {
    destinationPath = "s3://${var.postgresql_backup_s3_bucket}/postgresql"
    endpointURL     = var.postgresql_backup_s3_endpoint
    s3Credentials = {
      accessKeyId = {
        name = kubernetes_secret_v1.postgresql_s3_backup[0].metadata[0].name
        key  = "ACCESS_KEY_ID"
      }
      secretAccessKey = {
        name = kubernetes_secret_v1.postgresql_s3_backup[0].metadata[0].name
        key  = "SECRET_ACCESS_KEY"
      }
    }
  }
  retentionPolicy = "7d"
} : null
```

### 2. Add S3 Credentials Secret for PostgreSQL Backups (Terraform)

Create a new secret in the `postgresql` namespace (conditional on `postgresql_backup_enabled`):

```hcl
resource "kubernetes_secret_v1" "postgresql_s3_backup" {
  count = var.postgresql_backup_enabled ? 1 : 0

  metadata {
    name      = "postgresql-s3-backup"
    namespace = kubernetes_namespace_v1.postgresql.metadata[0].name
  }

  data = {
    ACCESS_KEY_ID     = var.postgresql_backup_s3_access_key
    SECRET_ACCESS_KEY = var.postgresql_backup_s3_secret_key
  }
}
```

### 3. Add New Variables to variables.tf (Terraform)

```hcl
# PostgreSQL CNPG backup variables
variable "postgresql_backup_enabled" {
  description = "Enable CNPG native PostgreSQL backups to S3"
  type        = bool
  default     = false
}

variable "postgresql_backup_s3_endpoint" {
  description = "S3 endpoint URL for PostgreSQL backups"
  type        = string
  default     = ""
}

variable "postgresql_backup_s3_bucket" {
  description = "S3 bucket name for PostgreSQL backups"
  type        = string
  default     = ""
}

variable "postgresql_backup_s3_access_key" {
  description = "S3 access key for PostgreSQL backups"
  type        = string
  sensitive   = true
  default     = ""
}

variable "postgresql_backup_s3_secret_key" {
  description = "S3 secret key for PostgreSQL backups"
  type        = string
  sensitive   = true
  default     = ""
}
```

### 4. Create ArgoCD Folder Structure

Create the following folder structure at the repository root:

```
k8s-homelab/
├── argocd/
│   └── postgresql/
│       ├── scheduled-backup.yaml
│       └── backup.yaml
└── terraform/
    └── ...
```

### 5. Create ScheduledBackup YAML (ArgoCD)

Create `argocd/postgresql/scheduled-backup.yaml`:

```yaml
apiVersion: postgresql.cnpg.io/v1
kind: ScheduledBackup
metadata:
  name: postgresql-daily
  namespace: postgresql
spec:
  # Daily at 3 AM UTC (uses 6-field cron: sec min hour day month weekday)
  schedule: "0 0 3 * * *"
  backupOwnerReference: cluster
  cluster:
    name: postgresql
```

### 6. Create Backup YAML Template (ArgoCD)

Create `argocd/postgresql/backup.yaml` as a template for on-demand backups:

```yaml
# On-demand backup template
# To trigger a backup, copy this file with a unique name or apply directly
# Example: kubectl apply -f backup.yaml
apiVersion: postgresql.cnpg.io/v1
kind: Backup
metadata:
  name: postgresql-manual
  namespace: postgresql
spec:
  cluster:
    name: postgresql
```

## Files to Modify/Create

### Terraform (sensitive data)

- [postgresql.tf](../postgresql.tf) - Add S3 secret and update Helm values with backup stanza
- [variables.tf](../variables.tf) - Add 5 new PostgreSQL backup variables

### ArgoCD (plain YAML)

- `argocd/postgresql/scheduled-backup.yaml` - ScheduledBackup CRD (new file)
- `argocd/postgresql/backup.yaml` - Backup CRD template (new file)

## Backup Comparison

| Feature | Longhorn Backup | CNPG Backup |

|---------|-----------------|-------------|

| Type | Storage-level snapshot | PostgreSQL-native (pg_basebackup) |

| WAL archiving | No | Yes (continuous) |

| Point-in-time recovery | No | Yes |

| Schedule | Daily at 2 AM | Daily at 3 AM |

| Retention | 7 snapshots | 7 days |

| S3 Bucket | Longhorn bucket | Separate PostgreSQL bucket |

| Managed by | Terraform | ArgoCD |

## Usage

### Step 1: Enable in Terraform

Add to `terraform.tfvars`:

```hcl
postgresql_backup_enabled       = true
postgresql_backup_s3_endpoint   = "https://s3.us-east-1.amazonaws.com"
postgresql_backup_s3_bucket     = "my-postgresql-backups"
postgresql_backup_s3_access_key = "AKIA..."
postgresql_backup_s3_secret_key = "..."
```

Run `terraform apply` to create the S3 secret and update the cluster.

### Step 2: Deploy via ArgoCD

Apply the YAML manifests via ArgoCD or manually:

```bash
kubectl apply -f argocd/postgresql/scheduled-backup.yaml
```

### Step 3: Trigger On-Demand Backup (optional)

```bash
kubectl apply -f argocd/postgresql/backup.yaml
```

Or create a unique backup:

```bash
kubectl create -f - <<EOF
apiVersion: postgresql.cnpg.io/v1
kind: Backup
metadata:
  name: postgresql-$(date +%Y%m%d-%H%M%S)
  namespace: postgresql
spec:
  cluster:
    name: postgresql
EOF
```