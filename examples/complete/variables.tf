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

variable "backstage_remote_clusters" {
  description = "Other clusters this Backstage lists (ADR-021). Empty by default."
  type = map(object({
    fqdn  = string
    token = string
    title = optional(string)
  }))
  default   = {}
  sensitive = true
}

variable "backstage_remote_reader_enabled" {
  description = "Expose this cluster's API over the Tailscale operator proxy (ADR-021 Phase 2). Default false. just provision only injects -var=env=…; enable with TF_VAR_backstage_remote_reader_enabled=true (do not print terraform output -json backstage_remote_reader)."
  type        = bool
  default     = false
}

variable "network_policies_enabled" {
  description = "ADR-019 NetworkPolicies in platform-apps/platform-system (k3d kube-router enforces them)"
  type        = bool
  default     = false
}

variable "mailpit_enabled" {
  description = "Mailpit is the k3d-only SMTP catcher so Pocket ID OTP login emails can be read during UI checks (ADR-023). Set false to skip it. Never add this to terraform/ or terraform-talos/."
  type        = bool
  default     = true
}
