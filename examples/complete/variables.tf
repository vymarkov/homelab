# Override knobs for greenfield bootstrap / just provision (-var).
# Non-secrets and feature defaults live in main.tf; secrets in secrets.enc.yaml.

variable "env" {
  description = "Deployment environment; suffixes Tailscale MagicDNS names when not prod"
  type        = string
  default     = "sandbox"
}

variable "argocd_root_app_enabled" {
  description = "Apply argocd/root-app.yaml after Argo CD Helm is ready (ADR-003). Keep false until Application CRDs exist."
  type        = bool
  default     = true
}

variable "tailscale_dnsconfig_enabled" {
  description = "Apply Tailscale DNSConfig after the operator Helm release exists"
  type        = bool
  default     = false
}

variable "pocketid_oidc_enabled" {
  description = "Manage Pocket ID OIDC clients (requires Healthy IdP)"
  type        = bool
  default     = true
}

variable "coder_enabled" {
  description = "Enable Coder namespace / Tailscale Ingress scaffolding"
  type        = bool
  default     = true
}

variable "coder_template_enabled" {
  description = "Publish Coder kubernetes template via coderd"
  type        = bool
  default     = false
}

variable "backstage_enabled" {
  description = "Deploy Backstage (ADR-018) into platform-apps; set false to test that a per-app flag leaves the shared namespaces alone"
  type        = bool
  default     = true
}

variable "network_policies_enabled" {
  description = "ADR-019 NetworkPolicies in platform-apps/platform-system (k3d kube-router enforces them)"
  type        = bool
  default     = false
}

variable "mailpit_enabled" {
  description = "ADR-023: Mailpit + pocket-id-smtp (k3d, ClusterIP). Default off (null/false). examples/complete coalesces unset to true; pass false to skip. Never add this to terraform/."
  type        = bool
  nullable    = true
  default     = null
}
