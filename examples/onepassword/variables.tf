variable "env" {
  description = "Deployment environment; suffixes Tailscale MagicDNS names when not prod"
  type        = string
  default     = "1password-example"
}

variable "onepassword_vault" {
  description = "Name of the dedicated 1Password vault (create this vault; do not use a personal vault)"
  type        = string
  default     = "homelab-vault"
}

variable "onepassword_item" {
  description = "Title of the 1Password item that holds module inputs as labeled fields"
  type        = string
  default     = "terraform"
}

variable "argocd_root_app_enabled" {
  description = "Apply argocd/root-app.yaml after Argo CD Helm is ready (ADR-003). The provision flow sets it false for the first applies."
  type        = bool
  default     = true
}

variable "pocketid_oidc_enabled" {
  description = "Manage Pocket ID OIDC clients (requires Healthy IdP)"
  type        = bool
  default     = true
}

variable "coder_enabled" {
  description = "Enable Coder namespace / Tailscale Ingress scaffolding. Needs Coder secrets; off by default here."
  type        = bool
  default     = false
}
