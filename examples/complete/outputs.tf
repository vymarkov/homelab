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

output "verdaccio_url" {
  description = "Verdaccio Tailscale URL (null when verdaccio_enabled is false)"
  value       = module.k8s.verdaccio_url != null ? nonsensitive(module.k8s.verdaccio_url) : null
}

output "backstage_remote_reader" {
  description = "FQDN and token so another k3d cluster's Backstage can reach this API (ADR-021). Never print."
  value       = module.k8s.backstage_remote_reader
  sensitive   = true
}

