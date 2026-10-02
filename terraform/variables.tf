variable "cloudflare_api_token" {
  description = "Cloudflare API token with Tunnel and DNS permissions"
  type        = string
  sensitive   = true
}

variable "cloudflare_account_id" {
  description = "Cloudflare account ID"
  type        = string
}

variable "cloudflare_zone_id" {
  description = "Cloudflare zone ID for the domain"
  type        = string
}

variable "linkding_enabled" {
  description = "Enable Linkding bookmark manager deployment"
  type        = bool
  default     = false
}

variable "linkding_hostname" {
  description = "Full hostname for linkding (e.g., linkding.example.com)"
  type        = string
}

variable "env" {
  description = "Deployment environment; suffixes Tailscale MagicDNS names when not prod (e.g. prod, sandbox)"
  type        = string
  default     = "prod"
}

variable "tailnet_network_name" {
  description = "Tailscale tailnet network name"
  type        = string
  default     = ""
}

variable "tailscale_oauth_client_id" {
  description = "Tailscale OAuth client ID for Terraform provider authentication"
  type        = string
  sensitive   = true
}

variable "tailscale_oauth_client_secret" {
  description = "Tailscale OAuth client secret for Terraform provider authentication"
  type        = string
  sensitive   = true
}

# ============================================================================
# Component Enable/Disable Variables
# Per terraform-k8s.mdc, every helm_release must be controllable via variable
# ============================================================================

# Core Infrastructure
variable "tailscale_operator_enabled" {
  description = "Enable Tailscale Kubernetes operator deployment"
  type        = bool
  default     = false
}

variable "tailscale_dnsconfig_enabled" {
  description = "Deploy Tailscale DNSConfig (in-cluster MagicDNS nameserver for Ingress/egress proxies). Requires tailscale_operator_enabled; CRDs must exist at plan time (Helm-first on greenfield)."
  type        = bool
  default     = true
}

variable "tailscale_nameserver_cluster_ip" {
  description = "Static ClusterIP for DNSConfig nameserver Service. Must match CoreDNS ts.net forward target (terraform-talos Corefile). Reserved away from kube-dns 10.96.0.10."
  type        = string
  default     = "10.96.0.20"
}

variable "tailscale_nameserver_image_tag" {
  description = "Image tag for tailscale/k8s-nameserver (DNSConfig)"
  type        = string
  default     = "unstable"
}

variable "longhorn_enabled" {
  description = "Enable Longhorn distributed storage deployment"
  type        = bool
  default     = false
}

variable "longhorn_ui_enabled" {
  description = "Enable Tailscale ingress for Longhorn UI"
  type        = bool
  default     = false
}

# Application Workloads
variable "plex_enabled" {
  description = "Enable Plex Media Server deployment"
  type        = bool
  default     = false
}

variable "plex_claim_token" {
  description = "Plex claim token from https://plex.tv/claim (valid for 4 minutes)"
  type        = string
  sensitive   = true
  default     = ""
}

variable "plex_media_storage_size" {
  description = "Size of the media PVC"
  type        = string
  default     = "100Gi"
}

variable "transmission_enabled" {
  description = "Enable Transmission torrent client deployment"
  type        = bool
  default     = false
}

variable "transmission_download_dir" {
  description = "Download directory within media mount for Transmission"
  type        = string
  default     = "/media/downloads"
}

variable "transmission_exit_node" {
  description = "Tailscale exit node hostname or IP for Transmission traffic"
  type        = string
}

# PostgreSQL variables
variable "cloudnative_pg_enabled" {
  description = "Enable PostgreSQL namespace, credential Secrets, and optional TF cluster Helm chart. CNPG operator is Argo-owned (platform-cnpg-operator)."
  type        = bool
  default     = false
}

variable "postgresql_storage_size" {
  description = "Size of the PostgreSQL data PVC"
  type        = string
  default     = "10Gi"
}

variable "postgresql_database_name" {
  description = "Name of the default database to create"
  type        = string
  default     = "app"
}

# Longhorn S3 backup variables
variable "longhorn_backup_enabled" {
  description = "Enable S3 backup for Longhorn volumes"
  type        = bool
  default     = false
}

variable "longhorn_backup_s3_endpoint" {
  description = "S3 endpoint URL for Longhorn backups (e.g., https://s3.us-east-1.amazonaws.com)"
  type        = string
  default     = ""
}

variable "longhorn_backup_s3_bucket" {
  description = "S3 bucket name for Longhorn backups"
  type        = string
  default     = ""
}

variable "longhorn_backup_s3_region" {
  description = "S3 region for Longhorn backups"
  type        = string
  default     = "us-east-1"
}

variable "longhorn_backup_s3_access_key" {
  description = "S3 access key for Longhorn backups"
  type        = string
  sensitive   = true
  default     = ""
}

variable "longhorn_backup_s3_secret_key" {
  description = "S3 secret key for Longhorn backups"
  type        = string
  sensitive   = true
  default     = ""
}

# PostgreSQL CNPG backup variables
variable "postgresql_backup_enabled" {
  description = "Enable CNPG native PostgreSQL backups to S3"
  type        = bool
  default     = true
}

variable "postgresql_backup_s3_endpoint" {
  description = "S3 endpoint URL for PostgreSQL backups"
  type        = string
  default     = ""
}

variable "postgresql_backup_s3_bucket" {
  description = "S3 bucket name for PostgreSQL backups"
  type        = string
  default     = ""
}

variable "postgresql_backup_s3_access_key" {
  description = "S3 access key for PostgreSQL backups"
  type        = string
  sensitive   = true
  default     = ""
}

variable "postgresql_backup_s3_secret_key" {
  description = "S3 secret key for PostgreSQL backups"
  type        = string
  sensitive   = true
  default     = ""
}

# Atuin variables
variable "atuin_enabled" {
  description = "Enable Atuin shell history sync server deployment"
  type        = bool
  default     = false
}

# Coder (ADR-007) — TF owns namespace + Tailscale Ingress + access-URL ConfigMap only.
variable "coder_enabled" {
  description = "Enable Coder namespace, coder-public ConfigMap, and Tailscale Ingress (Helm stays Argo)"
  type        = bool
  default     = false
}

# Coder templates (ADR-008) — publish via coderd after platform-coder is Healthy.
variable "coder_template_enabled" {
  description = "Publish Coder kubernetes template via coderd (requires Healthy platform-coder + coderd_api_token)"
  type        = bool
  default     = false
}

variable "coderd_api_token" {
  description = "Coder API session token for coderd provider (SOPS tfvars; create via UI or coder tokens create)"
  type        = string
  sensitive   = true
  default     = ""
}

# Coder GitHub App external auth (ADR-009) — private clone credentials, not UI login.
variable "coder_external_auth_enabled" {
  description = "Seed Secret/coder-github-external-auth and CODER_EXTERNAL_AUTH_0_* on coder-public (requires coder_enabled)"
  type        = bool
  default     = false
}

variable "coder_github_app_client_id" {
  description = "GitHub App client ID for Coder external auth (SOPS tfvars)"
  type        = string
  default     = ""
}

variable "coder_github_app_client_secret" {
  description = "GitHub App client secret for Coder external auth (SOPS tfvars)"
  type        = string
  sensitive   = true
  default     = ""
}

variable "coder_github_app_install_url" {
  description = "GitHub App install URL (https://github.com/apps/<slug>/installations/new) for CODER_EXTERNAL_AUTH_0_APP_INSTALL_URL"
  type        = string
  default     = ""
}

variable "atuin_open_registration" {
  description = "Allow open registration on Atuin server (set to false to manage users manually)"
  type        = bool
  default     = true
}

# ArgoCD variables
variable "argocd_enabled" {
  description = "Enable ArgoCD GitOps continuous delivery deployment"
  type        = bool
  default     = false
}

variable "argocd_ui_enabled" {
  description = "Enable Tailscale ingress for ArgoCD UI"
  type        = bool
  default     = false
}

variable "argocd_root_app_enabled" {
  description = "Apply argocd/root-app.yaml via kubernetes_manifest after Argo CD Helm is ready (ADR-003). Set false for platform-only or greenfield first apply before Application CRDs exist."
  type        = bool
  default     = true
}

variable "argocd_github_token" {
  description = "GitHub PAT (contents:read) for Argo CD to clone private repos. Stored in state. Empty = skip repo Secret."
  type        = string
  sensitive   = true
  default     = ""
}

variable "argocd_github_repo_url" {
  description = "Git repo URL for the Argo CD repository credential Secret"
  type        = string
  default     = "https://github.com/vymarkov/k8s-homelab.git"
}

variable "argocd_dex_github_enabled" {
  description = "Enable Argo CD SSO via bundled Dex + GitHub OAuth App (ADR-004)"
  type        = bool
  default     = false
}

variable "argocd_dex_github_client_id" {
  description = "GitHub OAuth App client ID for Argo CD Dex (manual OAuth App prereq)"
  type        = string
  sensitive   = true
  default     = ""
}

variable "argocd_dex_github_client_secret" {
  description = "GitHub OAuth App client secret for Argo CD Dex. Stored in state."
  type        = string
  sensitive   = true
  default     = ""
}

variable "argocd_dex_github_org" {
  description = "Optional GitHub org name for Dex connector filter; empty = no org filter"
  type        = string
  default     = ""
}

variable "argocd_dex_github_admins" {
  description = "GitHub usernames granted Argo CD role:admin via Dex SSO"
  type        = list(string)
  default     = []
}

# Argo CD backup/recovery (S3) - used by Argo CD Operator ArgoCDExport/import
variable "argocd_backup_enabled" {
  description = "Enable Argo CD backup/recovery resources (Secret, ArgoCDExport for S3)"
  type        = bool
  default     = false
}

variable "argocd_restore_from_backup" {
  description = "When true, ArgoCD CR spec.import is set to restore from ArgoCDExport (S3). Set back to false after successful restore."
  type        = bool
  default     = false
}

variable "argocd_backup_s3_bucket" {
  description = "S3 bucket name for Argo CD backup/restore (bucket name only, no s3:// prefix)"
  type        = string
  default     = ""
}

variable "argocd_backup_s3_region" {
  description = "S3 region for Argo CD backup bucket"
  type        = string
  default     = "us-east-1"
}

variable "argocd_backup_s3_endpoint" {
  description = "S3-compatible endpoint URL for Argo CD backup (MinIO, etc.). Leave empty for AWS."
  type        = string
  default     = ""
}

variable "argocd_backup_s3_access_key" {
  description = "S3 access key for Argo CD backup/restore"
  type        = string
  sensitive   = true
  default     = ""
}

variable "argocd_backup_s3_secret_key" {
  description = "S3 secret key for Argo CD backup/restore"
  type        = string
  sensitive   = true
  default     = ""
}

variable "argocd_backup_encryption_key" {
  description = "Encryption key for Argo CD export/import (must match the key used when backup was created). Base64-encoded."
  type        = string
  sensitive   = true
  default     = ""
}

variable "sops_secrets_operator_enabled" {
  description = "Enable sops-secrets-operator Helm release and age key Secret (in-cluster SOPS decrypt)"
  type        = bool
  default     = false
}

variable "sops_age_private_key" {
  description = "Age private key material for Secret sops-age-key-file (contents of keys.txt). Ends up in Terraform state. Prefer encrypted tfvars or TF_VAR_sops_age_private_key."
  type        = string
  sensitive   = true
  default     = ""
}

# Pocket ID OIDC clients (ADR-006 Layer 3) — trozz/pocketid provider
variable "pocketid_oidc_enabled" {
  description = "Manage Pocket ID OIDC clients via trozz/pocketid (requires Healthy IdP with STATIC_API_KEY; see docs/oidc-pocket-id.md). Default false so platform plans do not call the Pocket ID API."
  type        = bool
  default     = false
}

variable "pocketid_api_token" {
  description = "Pocket ID STATIC_API_KEY / provider token (UUID). Set POCKETID_API_TOKEN in .env before plan. Not SOPS."
  type        = string
  sensitive   = true
  default     = ""

  validation {
    condition     = !var.argocd_enabled || length(var.pocketid_api_token) >= 16
    error_message = "When argocd_enabled is true, set POCKETID_API_TOKEN (or pocketid_api_token) to a UUID string of at least 16 characters before plan."
  }
}

variable "pocketid_immich_callback_urls" {
  description = "OIDC redirect URIs for the Immich Pocket ID client (must match how browsers open Immich)"
  type        = list(string)
  default = [
    "http://192.168.8.231:30041/auth/login",
    "http://192.168.8.231:30041/user-settings",
    "app.immich:///oauth-callback",
    "http://192.168.8.231:30041/api/oauth/mobile-redirect",
  ]
}

variable "pocketid_coder_callback_urls" {
  description = "OIDC redirect URIs for the Coder Pocket ID client (must match CODER_ACCESS_URL + /api/v2/users/oidc/callback)"
  type        = list(string)
  default = [
    "https://coder.tailc64409.ts.net/api/v2/users/oidc/callback",
  ]
}

# ============================================================================
# Cursor My Machines self-hosted agents (ADR-010)
# ============================================================================

variable "cursor_self_hosted_agents_config" {
  description = "Cursor self-hosted agents configuration (knobs: mode, replicas, image, namespace, PVC)"
  type = object({
    enabled            = bool
    mode               = string
    replicas_min       = number
    replicas_max       = number
    image              = string
    workspace_repo_url = string
    dotfiles_repo_url  = string
    pvc = optional(object({
      size          = string
      storage_class = string
    }), null)
    namespace = optional(string, "cursor-agents")
  })
  default = {
    enabled            = false
    mode               = "my_machines"
    replicas_min       = 1
    replicas_max       = 1
    image              = "ghcr.io/vymarkov/k8s-homelab/devcontainer:master"
    workspace_repo_url = "https://github.com/vymarkov/k8s-homelab.git"
    dotfiles_repo_url  = "https://github.com/vymarkov/dotfiles.git"
    pvc = {
      size          = "50Gi"
      storage_class = "local-path"
    }
    namespace = "cursor-agents"
  }

  validation {
    condition     = var.cursor_self_hosted_agents_config.mode == "my_machines"
    error_message = "v1 only supports mode = \"my_machines\"."
  }
}

variable "cursor_self_hosted_agents_api_key" {
  description = "Personal Cursor API key for My Machines worker authentication (SOPS tfvars)"
  type        = string
  sensitive   = true
  default     = ""
}

variable "cursor_self_hosted_agents_github_pat" {
  description = "GitHub PAT for private git clone (k8s-homelab + dotfiles) and GHCR pull; needs Contents + read:packages (SOPS tfvars)"
  type        = string
  sensitive   = true
  default     = ""
}

variable "cursor_self_hosted_agents_github_username" {
  description = "GitHub username for GHCR docker login (with github_pat)"
  type        = string
  default     = ""
}

