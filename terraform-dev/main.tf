# Thin wrapper around terraform/ for local Talos development.
# Same pattern as terraform-dr/: consume the module, gate components with
# variables, keep state out of the production pg backend.
module "k8s" {
  source = "../terraform"

  # Cloudflare configuration (dummy values are fine when linkding is off)
  cloudflare_api_token  = var.cloudflare_api_token
  cloudflare_account_id = var.cloudflare_account_id
  cloudflare_zone_id    = var.cloudflare_zone_id

  # Linkding configuration
  linkding_enabled  = var.linkding_enabled
  linkding_hostname = var.linkding_hostname

  # Tailscale configuration
  env                             = var.env
  tailscale_operator_enabled      = var.tailscale_operator_enabled
  tailscale_dnsconfig_enabled     = var.tailscale_dnsconfig_enabled
  tailscale_nameserver_cluster_ip = var.tailscale_nameserver_cluster_ip
  tailscale_nameserver_image_tag  = var.tailscale_nameserver_image_tag
  tailnet_network_name            = var.tailnet_network_name
  tailscale_oauth_client_id       = var.tailscale_oauth_client_id
  tailscale_oauth_client_secret   = var.tailscale_oauth_client_secret

  # Transmission configuration
  transmission_enabled      = var.transmission_enabled
  transmission_download_dir = var.transmission_download_dir
  transmission_exit_node    = var.transmission_exit_node

  # Plex
  plex_enabled            = var.plex_enabled
  plex_claim_token        = var.plex_claim_token
  plex_media_storage_size = var.plex_media_storage_size

  # Longhorn — keep disabled on Docker Talos (no iSCSI). See docs/talos-dev-cluster.md.
  longhorn_enabled              = var.longhorn_enabled
  longhorn_ui_enabled           = var.longhorn_ui_enabled
  longhorn_backup_enabled       = var.longhorn_backup_enabled
  longhorn_backup_s3_region     = var.longhorn_backup_s3_region
  longhorn_backup_s3_bucket     = var.longhorn_backup_s3_bucket
  longhorn_backup_s3_access_key = var.longhorn_backup_s3_access_key
  longhorn_backup_s3_secret_key = var.longhorn_backup_s3_secret_key
  longhorn_backup_s3_endpoint   = var.longhorn_backup_s3_endpoint

  # PostgreSQL
  cloudnative_pg_enabled          = var.cloudnative_pg_enabled
  postgresql_storage_size         = var.postgresql_storage_size
  postgresql_database_name        = var.postgresql_database_name
  postgresql_backup_enabled       = var.postgresql_backup_enabled
  postgresql_backup_s3_endpoint   = var.postgresql_backup_s3_endpoint
  postgresql_backup_s3_bucket     = var.postgresql_backup_s3_bucket
  postgresql_backup_s3_access_key = var.postgresql_backup_s3_access_key
  postgresql_backup_s3_secret_key = var.postgresql_backup_s3_secret_key

  atuin_enabled                  = var.atuin_enabled
  atuin_open_registration        = var.atuin_open_registration
  coder_enabled                  = var.coder_enabled
  coder_template_enabled         = var.coder_template_enabled
  coderd_api_token               = var.coderd_api_token
  coder_external_auth_enabled    = var.coder_external_auth_enabled
  coder_github_app_client_id     = var.coder_github_app_client_id
  coder_github_app_client_secret = var.coder_github_app_client_secret
  coder_github_app_install_url   = var.coder_github_app_install_url

  argocd_enabled          = var.argocd_enabled
  argocd_ui_enabled       = var.argocd_ui_enabled
  argocd_root_app_enabled = var.argocd_root_app_enabled

  argocd_github_token    = var.argocd_github_token
  argocd_github_repo_url = var.argocd_github_repo_url

  argocd_dex_github_enabled       = var.argocd_dex_github_enabled
  argocd_dex_github_client_id     = var.argocd_dex_github_client_id
  argocd_dex_github_client_secret = var.argocd_dex_github_client_secret
  argocd_dex_github_org           = var.argocd_dex_github_org
  argocd_dex_github_admins        = var.argocd_dex_github_admins

  # ArgoCD backup configuration
  argocd_backup_enabled        = var.argocd_backup_enabled
  argocd_backup_encryption_key = var.argocd_backup_encryption_key
  argocd_backup_s3_bucket      = var.argocd_backup_s3_bucket
  argocd_backup_s3_region      = var.argocd_backup_s3_region
  argocd_backup_s3_access_key  = var.argocd_backup_s3_access_key
  argocd_backup_s3_secret_key  = var.argocd_backup_s3_secret_key
  argocd_backup_s3_endpoint    = var.argocd_backup_s3_endpoint
  argocd_restore_from_backup   = var.argocd_restore_from_backup

  # sops-secrets-operator (ADR-003)
  sops_secrets_operator_enabled = var.sops_secrets_operator_enabled
  sops_age_private_key          = var.sops_age_private_key

  # Pocket ID OIDC clients (ADR-006 Layer 3)
  pocketid_oidc_enabled         = var.pocketid_oidc_enabled
  pocketid_api_token            = var.pocketid_api_token
  pocketid_immich_callback_urls = var.pocketid_immich_callback_urls
  pocketid_coder_callback_urls  = var.pocketid_coder_callback_urls

  # Cursor My Machines self-hosted agents (ADR-010)
  cursor_self_hosted_agents_config          = var.cursor_self_hosted_agents_config
  cursor_self_hosted_agents_api_key         = var.cursor_self_hosted_agents_api_key
  cursor_self_hosted_agents_github_pat      = var.cursor_self_hosted_agents_github_pat
  cursor_self_hosted_agents_github_username = var.cursor_self_hosted_agents_github_username
}
