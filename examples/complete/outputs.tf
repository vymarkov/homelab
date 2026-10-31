output "argocd_admin_password" {
  description = "Password for the ArgoCD admin user"
  value       = module.k8s.argocd_admin_password
  sensitive   = true
}

output "argocd_url" {
  description = "Argo CD UI URL"
  value       = nonsensitive(module.k8s.argocd_url)
}

output "homepage_url" {
  description = "Homepage UI URL"
  value       = nonsensitive(module.k8s.homepage_url)
}

output "backstage_remote_reader" {
  description = "FQDN and token so another k3d cluster's Backstage can reach this API (ADR-021). Never print."
  value       = module.k8s.backstage_remote_reader
  sensitive   = true
}

# Passthrough for k3d consumers (null when object_storage_enabled is false).
output "object_storage_endpoint" {
  description = "In-cluster Garage S3 endpoint (path-style). Null when object_storage_enabled is false."
  value       = module.k8s.object_storage_endpoint
}

output "object_storage_region" {
  description = "In-cluster Garage S3 region. Null when object_storage_enabled is false."
  value       = module.k8s.object_storage_region
}

output "object_storage_bucket" {
  description = "Default Garage bucket name. Null when object_storage_enabled is false."
  value       = module.k8s.object_storage_bucket
}

output "object_storage_access_key_id" {
  description = "Garage/S3 access key id. Null when object_storage_enabled is false. Never print."
  value       = module.k8s.object_storage_access_key_id
  sensitive   = true
}

output "object_storage_secret_access_key" {
  description = "Garage/S3 secret access key. Null when object_storage_enabled is false. Never print."
  value       = module.k8s.object_storage_secret_access_key
  sensitive   = true
}
