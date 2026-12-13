# Override knobs for greenfield bootstrap / just provision (-var).
# Non-secrets and feature defaults live in main.tf; secrets in secrets.enc.yaml.

variable "env" {
  description = "Deployment environment; suffixes Tailscale MagicDNS names when not prod"
  type        = string
  default     = "sandbox"
}

variable "argocd_enabled" {
  description = "Enable Argo CD (ADR-026 row 14: verdaccio_enabled requires this)"
  type        = bool
  default     = true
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
  default     = false
}

variable "coder_template_enabled" {
  description = "Publish Coder kubernetes template via coderd"
  type        = bool
  default     = false
}

variable "backstage_enabled" {
  description = "Deploy Backstage (ADR-018) into platform-apps; set false to test that a per-app flag leaves the shared namespaces alone"
  type        = bool
  default     = false
}

variable "onetimesecret_enabled" {
  description = "Deploy OneTimeSecret (ADR-028) TF objects into platform-apps: ConfigMap onetimesecret-config and Pocket ID OIDC client/Secret; set false to skip"
  type        = bool
  default     = false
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
  description = "Create NetworkPolicies for platform-apps, platform-system, and garage. k3s embeds a NetworkPolicy controller, but homelab-sandbox k3d does not enforce (objects created, not attached in iptables)—do not use k3d to verify deny."
  type        = bool
  default     = false
}

variable "object_storage_enabled" {
  description = "Deploy in-cluster Garage (k3d default true). Set false only for ADR-026 precondition rows."
  type        = bool
  default     = true
}

variable "postgresql_backup_enabled" {
  description = "Create Secret postgresql-s3-backup for the GitOps CNPG Cluster (k3d default true; uses Garage). Git overlay features.k3d.yaml still sets backups.enabled; disable both together (see examples/complete README). terraform/ default chart values stay backups off."
  type        = bool
  default     = true
}

variable "object_storage_buckets" {
  description = "Extra Garage buckets (must include verdaccio when verdaccio_enabled and Garage is on; include cnpg when postgresql_backup_enabled; include vaultwarden-backup when vaultwarden_enabled; include forgejo-k3d-data and forgejo-k3d-backup when forgejo_enabled)"
  type        = list(string)
  default     = ["argocd", "verdaccio", "cnpg", "vaultwarden-backup", "forgejo-k3d-data", "forgejo-k3d-backup"]
}

variable "object_storage_bucket" {
  description = "GARAGE_DEFAULT_BUCKET / S3_BUCKET. Override with TF_VAR_object_storage_bucket."
  type        = string
  default     = "default"
}

variable "object_storage_access_key_id" {
  description = "Optional Garage access key id (GK + 24 lowercase hex). Null generates one."
  type        = string
  default     = null
}

variable "object_storage_secret_access_key" {
  description = "Optional Garage secret access key (64 lowercase hex). Null generates one."
  type        = string
  sensitive   = true
  default     = null
}

variable "verdaccio_enabled" {
  description = "Create Verdaccio Secrets / ConfigMap / Ingress in platform-apps (workload is Argo app-verdaccio, ADR-026)"
  type        = bool
  default     = false
}

variable "github_actions_runners_enabled" {
  description = "Create arc-systems / arc-runners, Secret gha-runner-github, and ingress-deny NetworkPolicies (workloads are Argo ARC apps, ADR-027). Default false so shared GitHub name gha-runners is opt-in; enable with TF_VAR_github_actions_runners_enabled=true on one cluster at a time and add both ARC entries to features.k3d.yaml (PAT already in committed examples/complete/secrets.enc.yaml as gha_runners.github_token)."
  type        = bool
  default     = false
}

variable "mailpit_enabled" {
  description = "Mailpit is the k3d-only SMTP catcher so Pocket ID OTP login emails can be read during UI checks (ADR-023). Set false to skip it. Never add this to terraform/."
  type        = bool
  default     = true
}

variable "t3_relay_enabled" {
  description = "Deploy the self-hosted T3 Connect relay through the module (ADR-039): namespace, config, mint key, Pocket ID client, and Argo app app-t3-relay. Default false; enable per cluster with a local *_override.tf (docs/runbooks/t3-relay-k3d.md)."
  type        = bool
  default     = false
}

# ADR-040: consumer overlay values, passed through to the module. Owner-approved
# exception to "apps on by default": not an app toggle, and any default would
# name some consumer's repo. Set them in a local terraform.tfvars to test.
variable "argocd_overlay_repo_url" {
  description = "Git repo with Helm value files for the apps in argocd_overlay_apps (ADR-040). Off by default."
  type        = string
  default     = ""
  nullable    = false
}

variable "argocd_overlay_revision" {
  description = "Revision of argocd_overlay_repo_url (ADR-040). Off by default."
  type        = string
  default     = "HEAD"
  nullable    = false
}

variable "argocd_overlay_path" {
  description = "Directory in argocd_overlay_repo_url with <Application name>.yaml files (ADR-040). Off by default."
  type        = string
  default     = "overlay"
  nullable    = false
}

variable "argocd_overlay_apps" {
  description = "Application names (Helm apps, or directory apps that are a local Helm chart) that get the overlay file (ADR-040). Off by default."
  type        = set(string)
  default     = []
  nullable    = false
}
