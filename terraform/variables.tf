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

variable "base_domain" {
  description = "Domain for app hostnames (<app><ts_suffix>.<base_domain>, ADR-035). Null or empty: <tailnet_network_name>.ts.net. Tailscale Ingresses only serve that domain, so override it only together with a different exposure provider."
  type        = string
  default     = null

  validation {
    condition = (
      !var.tailscale_operator_enabled ||
      (var.base_domain != null && var.base_domain != "") ||
      var.tailnet_network_name != ""
    )
    error_message = "With tailscale_operator_enabled, set base_domain or tailnet_network_name; otherwise hostnames become https://<app>..ts.net."
  }
}

# ADR-036: public Atuin through adyanth/cloudflare-operator. The operator
# always runs (Argo); everything below acts only when the token is set.
variable "cloudflare_api_token" {
  description = "Cloudflare API token for the public edge (ADR-036). Null or empty: no Secret, WAF rule or tunnel. Scopes: Account > Cloudflare Tunnel > Edit, Account > Account Settings > Read, Zone > DNS > Edit, Zone > Zone WAF > Edit (custom rules), on the one account and zone. Unsetting it after an apply destroys the public edge."
  type        = string
  sensitive   = true
  default     = null
  nullable    = true
}

variable "cloudflare_account_id" {
  description = "Cloudflare account ID for the ClusterTunnel (ADR-036). Required when cloudflare_api_token is set."
  type        = string
  default     = ""
}

variable "public_domain" {
  description = "Public Cloudflare zone, e.g. example.com (ADR-036). Required when cloudflare_api_token is set; the zone is looked up by this name."
  type        = string
  default     = ""
}

variable "atuin_public_subdomain" {
  description = "Public Atuin host is <atuin_public_subdomain>.<public_domain> (ADR-036)."
  type        = string
  default     = "atuin"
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
  description = "Static ClusterIP for DNSConfig nameserver Service. Reserved away from kube-dns 10.96.0.10."
  type        = string
  default     = "10.96.0.20"
}

variable "tailscale_nameserver_image_tag" {
  description = "Image tag for tailscale/k8s-nameserver (DNSConfig)"
  type        = string
  default     = "unstable"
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

variable "postgresql_backup_s3_destination_path" {
  description = "Full barman destinationPath (e.g. s3://cnpg/<prefix>). Empty → s3://<bucket>."
  type        = string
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

# Backstage (ADR-018) — TF owns backstage-public ConfigMap + Tailscale Ingress in platform-apps (ADR-019).
variable "backstage_enabled" {
  description = "Enable the Backstage backstage-public ConfigMap and Tailscale Ingress in platform-apps (Helm stays Argo app-backstage)"
  type        = bool
  default     = false
}

# OneTimeSecret (ADR-028) — TF owns onetimesecret-config ConfigMap + OIDC client/Secret in platform-apps (ADR-019).
variable "onetimesecret_enabled" {
  description = "Enable OneTimeSecret TF objects (ConfigMap onetimesecret-config, OIDC client/secret) in platform-apps"
  type        = bool
  default     = false
}

# Vaultwarden (ADR-041) — TF owns namespace vaultwarden, ConfigMap vaultwarden-public,
# the Tailscale Ingress and the Pocket ID OIDC client/group/Secret. The namespace
# itself follows argocd_enabled (Reloader lists it); everything else follows this flag.
variable "vaultwarden_enabled" {
  description = "Enable Vaultwarden TF objects (ConfigMap vaultwarden-public, Tailscale Ingress, OIDC client/group/Secret in namespace vaultwarden). The workload is the Argo app app-vaultwarden."
  type        = bool
  default     = false
}

# Jellyfin (ADR-056) — TF owns namespace jellyfin and the Tailscale Ingress. The
# namespace follows argocd_enabled (Reloader lists it); the Ingress and its
# Homepage tile follow this flag.
variable "jellyfin_enabled" {
  description = "Enable the Jellyfin Tailscale Ingress and Homepage tile in namespace jellyfin. The workload and its Pocket ID CRs are the Argo app app-jellyfin."
  type        = bool
  default     = false
}

# Plex Media Server (ADR-057) — TF owns the privileged namespace plex and the
# Tailscale Ingress, both only while this flag is on.
variable "plex_enabled" {
  description = "Enable the Plex namespace (PodSecurity privileged, for host networking), Tailscale Ingress and Homepage tile. The workload is the Argo app app-plex. Turning it off deletes the namespace and the Plex config PVC."
  type        = bool
  default     = false
}

# Forgejo (ADR-043) — TF owns the ConfigMap forgejo-public, the Tailscale Ingress, the
# Pocket ID OIDC client/group, Secret/forgejo-oidc and Secret/forgejo-s3 in platform-apps
# (ADR-019). The workload is the Argo app app-forgejo.
variable "forgejo_enabled" {
  description = "Enable Forgejo TF objects (ConfigMap forgejo-public, Tailscale Ingress, OIDC client/group/Secret, Secret forgejo-s3 in platform-apps). The workload is the Argo app app-forgejo."
  type        = bool
  default     = false
  nullable    = false
}

# Independent of forgejo_enabled (ADR-043 D10). Gates only the backup-bucket Secret; the
# backup CronJob itself is Argo values (argocd/apps/forgejo/values-backup.yaml).
variable "forgejo_backup_enabled" {
  description = "Create Secret/forgejo-backup-s3 (S3 keys + backup bucket) for the Forgejo backup CronJob. Needs forgejo_enabled and Garage or forgejo_s3_endpoint."
  type        = bool
  default     = false
  nullable    = false
}

# External S3 for Forgejo (ADR-043 owner decision Q9, 2026-12-07): set on a cluster
# without Garage (prod: Cloudflare R2). Null = the in-cluster Garage keys.
variable "forgejo_s3_endpoint" {
  description = "External S3 endpoint URL for Forgejo data and backups, scheme included (e.g. https://<account>.r2.cloudflarestorage.com). Null = in-cluster Garage (object_storage_enabled). https turns TLS on."
  type        = string
  default     = null

  validation {
    condition     = var.forgejo_s3_endpoint == null || can(regex("^https?://[^/]+$", var.forgejo_s3_endpoint))
    error_message = "forgejo_s3_endpoint must be http(s)://host[:port] without a path."
  }
}

variable "forgejo_s3_region" {
  description = "Region for forgejo_s3_endpoint. Null = \"auto\" (what Cloudflare R2 expects). Ignored with Garage."
  type        = string
  default     = null
}

variable "forgejo_s3_access_key_id" {
  description = "Access key for forgejo_s3_endpoint (both Forgejo buckets). Required when the endpoint is set. Keep it in the cluster's encrypted tfvars."
  type        = string
  default     = null
  sensitive   = true

  validation {
    condition     = var.forgejo_s3_endpoint == null || var.forgejo_s3_access_key_id != null
    error_message = "forgejo_s3_endpoint needs forgejo_s3_access_key_id."
  }
}

variable "forgejo_s3_secret_access_key" {
  description = "Secret key for forgejo_s3_endpoint. Required when the endpoint is set. Keep it in the cluster's encrypted tfvars."
  type        = string
  default     = null
  sensitive   = true

  validation {
    condition     = var.forgejo_s3_endpoint == null || var.forgejo_s3_secret_access_key != null
    error_message = "forgejo_s3_endpoint needs forgejo_s3_secret_access_key."
  }
}

variable "forgejo_data_bucket" {
  description = "Bucket for Forgejo LFS, attachments, avatars and packages (Secret forgejo-s3). With Garage it must be in object_storage_buckets; with forgejo_s3_endpoint it must already exist there."
  type        = string
  default     = "forgejo-data"
  nullable    = false

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$", var.forgejo_data_bucket))
    error_message = "forgejo_data_bucket must be an S3 bucket name: 3-63 characters, lowercase letters, digits, dots and hyphens."
  }
}

variable "forgejo_backup_bucket" {
  description = "Bucket for the Forgejo backup sets (Secret forgejo-backup-s3). With Garage it must be in object_storage_buckets; with forgejo_s3_endpoint it must already exist there."
  type        = string
  default     = "forgejo-backup"
  nullable    = false

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$", var.forgejo_backup_bucket))
    error_message = "forgejo_backup_bucket must be an S3 bucket name: 3-63 characters, lowercase letters, digits, dots and hyphens."
  }
}

# LiteLLM (ADR-047) — TF owns ConfigMap litellm-public, the Tailscale Ingress,
# the Pocket ID group/client and Secret/litellm-oidc in platform-apps (ADR-019).
# The workload is the Argo app app-litellm.
variable "litellm_enabled" {
  description = "Enable LiteLLM TF objects (ConfigMap litellm-public, Tailscale Ingress, OIDC group/client/Secret in platform-apps). The workload is the Argo app app-litellm."
  type        = bool
  default     = false
  nullable    = false
}

# Hermes Agent (ADR-029) — TF owns hermes-config ConfigMap, Secret hermes-leader,
# and public Pocket ID client in platform-apps (ADR-019). Workload is Argo hermes-roster.
variable "hermes_agent_enabled" {
  description = "Enable Hermes TF objects (ConfigMap hermes-config, Secret hermes-leader, Pocket ID public client) in platform-apps; workload is Argo hermes-roster"
  type        = bool
  default     = false
}

variable "hermes_openrouter_api_key" {
  description = "OpenRouter API key for Hermes (ADR-029). k3d: hermes.openrouter_api_key in examples/complete/secrets.enc.yaml. Prod: hermes_openrouter_api_key in the deployment tfvars (private homelab-infra repo). Never Helm values."
  type        = string
  sensitive   = true
  default     = ""
}

variable "hermes_telegram_bot_token" {
  description = "Telegram bot token for Hermes (ADR-029). k3d: hermes.telegram_bot_token in examples/complete/secrets.enc.yaml. Prod: hermes_telegram_bot_token in the deployment tfvars (private homelab-infra repo). Never Helm values."
  type        = string
  sensitive   = true
  default     = ""
}

variable "hermes_api_server_key" {
  description = "Bearer key for Hermes OpenAI-compatible API :8642 (ADR-029). k3d: hermes.api_server_key in examples/complete/secrets.enc.yaml. Prod: hermes_api_server_key in the deployment tfvars (private homelab-infra repo). Never Helm values."
  type        = string
  sensitive   = true
  default     = ""
}

variable "hermes_mcp_gateway_key" {
  description = "LiteLLM MCP gateway virtual key for Hermes (sent as x-litellm-api-key: Bearer <key>; MCP_GATEWAY_KEY in Secret hermes-leader). k3d: hermes.mcp_gateway_key in examples/complete/secrets.enc.yaml. Prod: hermes.mcp_gateway_key in the private homelab-infra repo's SOPS secrets.yaml. Never Helm values."
  type        = string
  sensitive   = true
  default     = ""
}

variable "hermes_mcp_gateway_url" {
  description = "LiteLLM MCP gateway URL injected into Hermes config.mcp_servers.litellm by ApplicationSet hermes-roster (ADR-035 cluster parameter; the URL is not secret). Empty omits the litellm entry. k3d: the literal in examples/complete/main.tf. Prod: the deployment repo's main.tf."
  type        = string
  default     = ""
}

variable "hermes_telegram_allowed_users" {
  description = "Comma-separated Telegram numeric user IDs for TELEGRAM_ALLOWED_USERS (ADR-029). Empty keeps pairing-only admission. Written to ConfigMap hermes-config."
  type        = string
  default     = ""
}

variable "backstage_coder_token" {
  description = "Coder API token for the Backstage workspaces plugin (SOPS; Template Admin user, workspace:read user:read). Empty disables the plugin. ADR-024."
  type        = string
  sensitive   = true
  default     = ""
}

variable "backstage_remote_clusters" {
  description = "Other clusters this Backstage lists (ADR-021). Key = cluster name shown in the tab."
  type = map(object({
    fqdn  = string # e.g. tailscale-operator-sbx-b.<tailnet>.ts.net
    token = string # that cluster's backstage-remote-reader token (SOPS tfvars)
    title = optional(string)
  }))
  default   = {}
  sensitive = true
}

variable "backstage_remote_reader_enabled" {
  description = "Expose this cluster's API over the Tailscale operator proxy for other Backstage instances (ADR-021 Phase 2). Off by default."
  type        = bool
  default     = false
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

variable "argocd_features_profile" {
  description = "Argo features overlay / profiles/<name> (prod, k3d, disaster-recovery-test)"
  type        = string
  default     = "prod"

  validation {
    condition = contains(
      ["prod", "k3d", "disaster-recovery-test"],
      var.argocd_features_profile
    )
    error_message = "argocd_features_profile must be prod, k3d, or disaster-recovery-test."
  }
}

variable "argocd_github_token" {
  description = "HTTPS token Argo CD uses to clone the code repo (argocd_github_repo_url) on any Git host: GitHub PAT (Contents: read), GitLab or Gitea/Forgejo token with read access. The name is historical. Stored in state. Empty = skip the repo Secret (public repo)."
  type        = string
  sensitive   = true
  default     = ""
}

variable "argocd_repo_username" {
  description = "Username Argo CD sends with argocd_github_token. GitHub accepts any (default x-access-token); GitLab oauth2 or the token name; Gitea/Forgejo the account name."
  type        = string
  default     = "x-access-token"

  validation {
    condition     = length(trimspace(var.argocd_repo_username)) > 0
    error_message = "argocd_repo_username must not be empty."
  }
}

variable "argocd_github_repo_url" {
  description = "Git repo URL of the code repo: Argo CD credential Secret, root source and ApplicationSet generators"
  type        = string
  default     = "https://github.com/vymarkov/homelab.git"

  validation {
    condition     = length(trimspace(var.argocd_github_repo_url)) > 0
    error_message = "argocd_github_repo_url must not be empty (root and ApplicationSets would get an empty repoURL)."
  }
}

variable "argocd_code_revision" {
  description = "Git revision of the code repo for the root Application and ApplicationSets. Empty renders HEAD."
  type        = string
  default     = "HEAD"
  nullable    = false
}

variable "argocd_app_source_overrides" {
  description = <<-EOT
    Per-app source override for directory apps of the homelab ApplicationSet,
    keyed by Application name (features.yaml `name`). Typical use: a private
    kustomize overlay that uses this repo's argocd/apps/<app> as a remote base.
    Argo CD needs read access to repo_url (repository Secret owned by the
    caller). Empty map = no change.
  EOT
  type = map(object({
    repo_url = string
    revision = optional(string, "HEAD")
    path     = string
  }))
  default  = {}
  nullable = false

  validation {
    condition = alltrue([
      for o in values(var.argocd_app_source_overrides) :
      length(trimspace(o.repo_url)) > 0 && length(trimspace(o.path)) > 0 && length(trimspace(o.revision)) > 0
    ])
    error_message = "argocd_app_source_overrides entries need non-empty repo_url, path and revision."
  }
}

variable "argocd_app_enable_overrides" {
  description = "Application names (features.yaml `name`) that the homelab ApplicationSet turns on for this cluster only, on top of the profile overlay. For opt-in apps a profile must not enable everywhere (ADR-038). Empty = no change."
  type        = set(string)
  default     = []
  nullable    = false
}

variable "argocd_overlay_repo_url" {
  description = "Consumer Git repo with Helm value files layered onto the apps in argocd_overlay_apps (ADR-040). Empty = overlay off; rendered Applications unchanged. Never a module default: each consumer sets its own."
  type        = string
  default     = ""
  nullable    = false
}

variable "argocd_overlay_revision" {
  description = "Git revision of argocd_overlay_repo_url (ADR-040), pinned independently of argocd_code_revision. Empty renders HEAD."
  type        = string
  default     = "HEAD"
  nullable    = false
}

variable "argocd_overlay_path" {
  description = "Directory in argocd_overlay_repo_url that holds <Application name>.yaml per listed app (ADR-040). Leading and trailing slashes are trimmed."
  type        = string
  default     = "overlay"
  nullable    = false
}

variable "argocd_overlay_apps" {
  description = "Application names (features.yaml `name`; Helm apps and directory apps that are a local Helm chart) that get $overlay/<argocd_overlay_path>/<name>.yaml after their module values (ADR-040). The file must exist; a name that matches no app does nothing. Empty = overlay off."
  type        = set(string)
  default     = []
  nullable    = false

  validation {
    condition     = length(var.argocd_overlay_apps) == 0 || length(trimspace(var.argocd_overlay_repo_url)) > 0
    error_message = "argocd_overlay_apps needs argocd_overlay_repo_url (ADR-040)."
  }
}

variable "t3_relay_enabled" {
  description = "Deploy the self-hosted T3 Connect relay (ADR-039): namespace t3-relay, config, Terraform-generated Ed25519 mint key, Pocket ID client and group (operator CRs, ADR-037), and Argo app app-t3-relay. Needs a published relay image and in-cluster ts.net resolution (docs/runbooks/t3-relay-k3d.md). Default false."
  type        = bool
  default     = false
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

# ADR-052: External Secrets Operator. Default off in the reusable module.
# examples/complete enables ESO and reads dummy SopsSecrets from this repo.
variable "external_secrets_enabled" {
  description = "Enable External Secrets Operator Helm release in namespace external-secrets (ADR-052)"
  type        = bool
  default     = false
}

variable "eso_sops_provider_enabled" {
  description = "Enable eso-sops-provider, its namespace, TLS material and bootstrap Secrets (ADR-052). Requires external_secrets_enabled."
  type        = bool
  default     = false

  validation {
    condition     = !var.eso_sops_provider_enabled || var.external_secrets_enabled
    error_message = "eso_sops_provider_enabled requires external_secrets_enabled."
  }
}

variable "eso_sops_cutover" {
  description = "ADR-052 release N: adds the orphan-prune syncOptions for the cutover apply. Requires both ESO flags. `secretsBackend=eso` alone selects the ExternalSecret paths. Leave false after cutover (release N+1)."
  type        = bool
  default     = false

  validation {
    condition     = !var.eso_sops_cutover || (var.external_secrets_enabled && var.eso_sops_provider_enabled)
    error_message = "eso_sops_cutover requires external_secrets_enabled and eso_sops_provider_enabled."
  }
}

variable "secrets_repo_clone_url" {
  description = "HTTPS clone URL of the private secrets repo (ADR-052 D3/D6). Empty unless eso_sops_provider_enabled. Never commit a real URL to this public module."
  type        = string
  sensitive   = true
  default     = ""
}

variable "secrets_repo_read_token" {
  description = "Read-only Git token for the secrets repo clone (ADR-052 D6). Ends up in Terraform state."
  type        = string
  sensitive   = true
  default     = ""
}

variable "secrets_repo_branch" {
  description = "Git branch of the secrets repo. Empty keeps the bootstrap default (main)."
  type        = string
  default     = ""
}

variable "secrets_repo_path" {
  description = "Optional path prefix inside the secrets repo. Empty walks the whole clone."
  type        = string
  default     = ""
}

variable "eso_sops_additional_ca_pems" {
  description = "Extra CA PEMs trusted in every SecretStore caBundle during ADR-052 D13 CA rotation. Empty in steady state."
  type        = list(string)
  default     = []
}

variable "eso_sops_ca_cert_pem" {
  description = "Optional CA certificate PEM for ADR-052 D13 rotation. Empty uses the Terraform-generated CA."
  type        = string
  default     = ""

  validation {
    condition     = (var.eso_sops_ca_cert_pem == "") == (var.eso_sops_ca_key_pem == "")
    error_message = "Set both eso_sops_ca_cert_pem and eso_sops_ca_key_pem, or leave both empty."
  }
}

variable "eso_sops_ca_key_pem" {
  description = "Optional CA private key PEM matching eso_sops_ca_cert_pem. Empty uses the Terraform-generated key."
  type        = string
  sensitive   = true
  default     = ""
}

# Pocket ID OIDC (ADR-037): always on with Argo CD. Clients and groups are
# pocket-id-operator CRs (each app's values, helm/charts/pocket-id-clients).
variable "pocketid_adopt_existing_secrets" {
  description = "ADR-037 cutover only: set every OIDC client CR to storeClientSecret=false, so pocket-id-operator keeps the client secret already in each credentials Secret and never mints one. Turn it on for the first sync of the operator on a deployment whose clients Terraform created, and off again once every login works. Default false."
  type        = bool
  default     = false
}

variable "pocketid_api_token" {
  description = "Pocket ID STATIC_API_KEY (UUID), seeded into Secret pocket-id-static-api; the operator authenticates with it. Set POCKETID_API_TOKEN in .env before plan. Not SOPS."
  type        = string
  sensitive   = true
  default     = ""

  validation {
    condition     = !var.argocd_enabled || length(var.pocketid_api_token) >= 16
    error_message = "When argocd_enabled is true, set POCKETID_API_TOKEN (or pocketid_api_token) to a UUID string of at least 16 characters before plan."
  }
}

# ============================================================================
# Cursor My Machines self-hosted agents (ADR-010)
# ============================================================================

variable "cursor_self_hosted_agents_config" {
  description = "Cursor self-hosted agents configuration (knobs: mode, fixed replica count, image, namespace, PVC, extra env)"
  type = object({
    enabled            = bool
    mode               = string
    replicas           = number
    image              = string
    workspace_repo_url = string
    dotfiles_repo_url  = string
    pvc = optional(object({
      size          = string
      storage_class = string
    }), null)
    namespace                   = optional(string, "cursor-agents")
    extra_env                   = optional(map(string), {})
    extra_env_restart_on_change = optional(bool, true)
  })
  default = {
    enabled            = false
    mode               = "my_machines"
    replicas           = 1
    image              = "ghcr.io/vymarkov/homelab/devcontainer:master"
    workspace_repo_url = "" # required when enabled; no default
    dotfiles_repo_url  = "" # empty = skip dotfiles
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

  validation {
    condition     = !var.cursor_self_hosted_agents_config.enabled || length(trimspace(var.cursor_self_hosted_agents_config.workspace_repo_url)) > 0
    error_message = "workspace_repo_url is required when cursor_self_hosted_agents_config.enabled is true."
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

# NetworkPolicy in platform-apps / platform-system / garage / arc-*.
# Off until the CNI ADR: prod flannel does not enforce it. The shared namespaces
# themselves have no flag. Garage policies also need object_storage_enabled.
# arc-systems / arc-runners policies also need github_actions_runners_enabled (ADR-027).
variable "network_policies_enabled" {
  description = "Create default-deny ingress + per-app allow NetworkPolicies in platform-apps, platform-system, garage, and arc-systems/arc-runners"
  type        = bool
  default     = false
}

# In-cluster S3 (Garage). Default false so prod/DR plans are unchanged.
variable "object_storage_enabled" {
  description = "Enable in-cluster Garage S3 in namespace garage (dev/k3d). Leave false on prod and DR."
  type        = bool
  default     = false
}

variable "object_storage_bucket" {
  description = "GARAGE_DEFAULT_BUCKET / S3_BUCKET for the generic credentials Secret. Required when object_storage_enabled is true (no module default)."
  type        = string
  default     = null
  nullable    = true

  validation {
    condition = (
      var.object_storage_bucket == null ||
      length(trimspace(var.object_storage_bucket)) > 0
    )
    error_message = "object_storage_bucket must be null or a non-empty string."
  }

  validation {
    condition = (
      !var.object_storage_enabled ||
      (var.object_storage_bucket != null && length(trimspace(var.object_storage_bucket)) > 0)
    )
    error_message = "object_storage_bucket must be set when object_storage_enabled is true."
  }
}

variable "object_storage_buckets" {
  description = "Extra Garage buckets created by the chart post-install Job (S3 CreateBucket). No module default; callers pass the list (e.g. argocd, verdaccio)."
  type        = list(string)
  default     = []

  validation {
    condition = alltrue([
      for b in var.object_storage_buckets : length(trimspace(b)) > 0
    ])
    error_message = "object_storage_buckets entries must be non-empty."
  }
}

variable "object_storage_access_key_id" {
  description = "GARAGE_DEFAULT_ACCESS_KEY / AWS_ACCESS_KEY_ID. Null generates GK + 24 lowercase hex."
  type        = string
  default     = null

  validation {
    condition = (
      var.object_storage_access_key_id == null ||
      can(regex("^GK[0-9a-f]{24}$", var.object_storage_access_key_id))
    )
    error_message = "object_storage_access_key_id must be null or GK + 24 lowercase hex."
  }
}

variable "object_storage_secret_access_key" {
  description = "GARAGE_DEFAULT_SECRET_KEY / AWS_SECRET_ACCESS_KEY. Null generates 64 lowercase hex."
  type        = string
  sensitive   = true
  default     = null

  validation {
    condition = (
      var.object_storage_secret_access_key == null ||
      can(regex("^[0-9a-f]{64}$", var.object_storage_secret_access_key))
    )
    error_message = "object_storage_secret_access_key must be null or 64 lowercase hex."
  }

  validation {
    condition = (
      (var.object_storage_access_key_id == null) ==
      (var.object_storage_secret_access_key == null)
    )
    error_message = "Set both object_storage access-key variables, or leave both null."
  }
}

# DR: CNPG bootstrap recovery from object store
variable "postgresql_restore_from_object_store" {
  description = "Enable CNPG bootstrap recovery from object store"
  type        = bool
  default     = false
}

variable "postgresql_restore_cluster_name" {
  description = "Source cluster name in the object store for recovery"
  type        = string
  default     = ""
}

variable "postgresql_restore_destination_path" {
  description = "e.g. s3://cnpg/<prefix> for the recovery destination"
  type        = string
  default     = ""
}

variable "pod_resource_policy_bindings" {
  description = "ADR-060 service bindings for the Pods Terraform installs. Add a service only after its Pods have verified requests and limits: argocd, external-secrets, sops-secrets-operator, eso-sops-provider, tailscale-operator, tailscale-proxy, tailscale-nameserver, cursor-agent."
  type        = set(string)
  default     = []

  validation {
    condition = alltrue([for s in var.pod_resource_policy_bindings : contains([
      "argocd", "external-secrets", "sops-secrets-operator", "eso-sops-provider",
      "tailscale-operator", "tailscale-proxy", "tailscale-nameserver", "cursor-agent",
    ], s)])
    error_message = "pod_resource_policy_bindings: unknown service; see the variable description."
  }
}
