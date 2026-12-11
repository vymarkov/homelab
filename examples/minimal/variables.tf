# Override knobs for greenfield bootstrap / just provision (-var).
# Everything else in main.tf is literal: this example has no secrets file.

variable "env" {
  description = "Deployment environment; suffixes Tailscale MagicDNS names when not prod"
  type        = string
  default     = "minimal"
}

variable "argocd_root_app_enabled" {
  description = "Apply argocd/root-app.yaml after Argo CD Helm is ready (ADR-003). Keep false until Application CRDs exist."
  type        = bool
  default     = true
}

variable "cloudnative_pg_enabled" {
  description = "Terraform owns the CNPG Cluster (this profile disables the Argo-owned cluster apps). Keep false on the first applies until platform-cnpg-operator is Healthy and the CRDs exist; just provision stages it."
  type        = bool
  default     = true
}
