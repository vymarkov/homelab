# Complete example: consume terraform/ against local k3d with SOPS-encrypted secrets.
# Non-secret config is literal here. Sensitive values come from secrets.enc.yaml
# via carlpett/sops (no plaintext terraform.tfvars).

data "sops_file" "secrets" {
  source_file = "${path.module}/secrets.enc.yaml"
}

locals {
  secrets = yamldecode(data.sops_file.secrets.raw)
}

module "k8s" {
  source = "../../terraform"

  # --- secrets (from SOPS) ---
  cloudflare_api_token                      = local.secrets.cloudflare_api_token
  tailscale_oauth_client_id                 = local.secrets.tailscale_oauth_client_id
  tailscale_oauth_client_secret             = local.secrets.tailscale_oauth_client_secret
  postgresql_backup_s3_access_key           = local.secrets.postgresql_backup_s3_access_key
  postgresql_backup_s3_secret_key           = local.secrets.postgresql_backup_s3_secret_key
  argocd_backup_s3_access_key               = local.secrets.argocd_backup_s3_access_key
  argocd_backup_s3_secret_key               = local.secrets.argocd_backup_s3_secret_key
  argocd_backup_encryption_key              = local.secrets.argocd_backup_encryption_key
  argocd_github_token                       = local.secrets.argocd_github_token
  sops_age_private_key                      = local.secrets.sops_age_private_key
  pocketid_api_token                        = local.secrets.pocketid_api_token
  coderd_api_token                          = local.secrets.coderd_api_token
  coder_github_app_client_id                = local.secrets.coder_github_app_client_id
  coder_github_app_client_secret            = local.secrets.coder_github_app_client_secret
  cursor_self_hosted_agents_api_key         = local.secrets.cursor_self_hosted_agents_api_key
  cursor_self_hosted_agents_github_pat      = local.secrets.cursor_self_hosted_agents_github_pat
  cursor_self_hosted_agents_github_username = local.secrets.cursor_self_hosted_agents_github_username

  # --- non-secrets (literals) ---
  cloudflare_account_id = "dev-unused"
  cloudflare_zone_id    = "dev-unused"
  linkding_hostname     = "linkding.localhost"
  linkding_enabled      = false

  env                             = var.env
  tailnet_network_name            = ""
  tailscale_operator_enabled      = true
  tailscale_dnsconfig_enabled     = var.tailscale_dnsconfig_enabled
  tailscale_nameserver_cluster_ip = "10.96.0.20"
  tailscale_nameserver_image_tag  = "unstable"

  cloudnative_pg_enabled        = false
  postgresql_storage_size       = "10Gi"
  postgresql_database_name      = "app"
  postgresql_backup_enabled     = false
  postgresql_backup_s3_endpoint = ""
  postgresql_backup_s3_bucket   = ""

  atuin_enabled           = false
  atuin_open_registration = true

  argocd_enabled          = true
  argocd_ui_enabled       = true
  argocd_root_app_enabled = var.argocd_root_app_enabled
  argocd_github_repo_url  = "https://github.com/vymarkov/k8s-homelab.git"

  argocd_backup_enabled      = false
  argocd_backup_s3_bucket    = ""
  argocd_backup_s3_region    = "us-east-1"
  argocd_backup_s3_endpoint  = ""
  argocd_restore_from_backup = false

  sops_secrets_operator_enabled = true

  coder_enabled                = var.coder_enabled
  coder_template_enabled       = var.coder_template_enabled
  coder_external_auth_enabled  = var.coder_external_auth_enabled
  coder_github_app_install_url = ""

  pocketid_oidc_enabled = var.pocketid_oidc_enabled
  pocketid_immich_callback_urls = [
    "http://192.168.8.231:30041/auth/login",
    "app.immich:///oauth-callback",
  ]
  pocketid_coder_callback_urls = [
    "https://coder.tailc64409.ts.net/api/v2/users/oidc/callback",
  ]

  cursor_self_hosted_agents_config = {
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
}
