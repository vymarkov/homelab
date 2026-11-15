output "homepage_url" {
  description = "Homepage UI URL (always-on in the module)"
  value       = module.k8s.homepage_url
}

# Used by the shared phased provision flow (examples/justfile.common).
output "argocd_admin_password" {
  description = "Password for the ArgoCD admin user"
  value       = module.k8s.argocd_admin_password
  sensitive   = true
}

output "argocd_url" {
  description = "Argo CD UI URL"
  value       = nonsensitive(module.k8s.argocd_url)
}
