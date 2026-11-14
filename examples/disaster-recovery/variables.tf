# Override knobs for greenfield bootstrap / just provision (-var).
# Non-secrets and feature defaults live in main.tf; secrets in secrets.enc.yaml.

variable "argocd_root_app_enabled" {
  description = "Apply argocd/root-app.yaml after Argo CD Helm is ready (ADR-003). Keep false until Application CRDs exist."
  type        = bool
  default     = true
}

# Host Compose Garage overrides for CNPG Secret (just provision passes -var).
variable "postgresql_backup_s3_endpoint" {
  description = "Override CNPG backup/restore S3 endpoint (host Garage)"
  type        = string
  default     = ""
}

variable "postgresql_backup_s3_bucket" {
  description = "Override CNPG backup/restore S3 bucket"
  type        = string
  default     = ""
}

variable "postgresql_backup_s3_access_key" {
  description = "Host Garage access key for postgresql-s3-backup Secret"
  type        = string
  sensitive   = true
  default     = ""
}

variable "postgresql_backup_s3_secret_key" {
  description = "Host Garage secret key for postgresql-s3-backup Secret"
  type        = string
  sensitive   = true
  default     = ""
}

variable "postgresql_backup_s3_destination_path" {
  description = "Optional destinationPath override for TF-owned backup Secret metadata"
  type        = string
  default     = ""
}

variable "cloudnative_pg_enabled" {
  description = "Enable TF helm_release.postgresql_cluster. Provision sets false until CNPG CRDs exist."
  type        = bool
  default     = true
}
