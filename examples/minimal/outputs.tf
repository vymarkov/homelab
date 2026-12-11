output "argocd_admin_password" {
  description = "Password for the ArgoCD admin user (generated; also in terraform output -raw)"
  value       = module.k8s.argocd_admin_password
  sensitive   = true
}

output "verdaccio_password" {
  description = "Verdaccio htpasswd user ci's password (bcrypt hash is in Secret verdaccio-htpasswd)"
  value       = random_password.verdaccio_ci.result
  sensitive   = true
}

output "postgresql_app_password" {
  description = "Password for the PostgreSQL app user (generated)"
  value       = module.k8s.postgresql_app_password
  sensitive   = true
}

output "postgresql_superuser_password" {
  description = "Password for the PostgreSQL superuser (generated)"
  value       = module.k8s.postgresql_superuser_password
  sensitive   = true
}
