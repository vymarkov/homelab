output "argocd_admin_password" {
  description = "Password for the ArgoCD admin user"
  value       = module.k8s.argocd_admin_password
  sensitive   = true
}
