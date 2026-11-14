# Disaster-recovery: ONE root, TWO module.k8s instances against local k3d, with
# aliased providers pointing at hardcoded kubeconfig paths. Single local state;
# the Justfile/CI drive Terraform with -target=module.k8s_<role>. CNPG Cluster
# is Terraform-owned on both clusters (cloudnative_pg_enabled); Argo owns the
# operator only. Host Compose Garage for backups/restore; recovery uses
# postgresql_restore_*.
# See docs/superpowers/specs/2026-11-14-dr-single-root-dual-module-target-design.md.

data "sops_file" "secrets" {
  source_file = "${path.module}/secrets.enc.yaml"
}

locals {
  secrets                         = yamldecode(data.sops_file.secrets.raw)
  tailscale_nameserver_cluster_ip = "10.43.0.20"
}

module "k8s_source" {
  source    = "../../terraform"
  providers = { kubernetes = kubernetes.source, helm = helm.source }

  env = "k3ddrsrc"

  argocd_github_token  = local.secrets.argocd.github_token
  sops_age_private_key = local.secrets.sops_operator.age_private_key
  pocketid_api_token   = local.secrets.pocket_id.api_token

  coder_enabled                  = false
  coder_template_enabled         = false
  coder_external_auth_enabled    = true
  coderd_api_token               = local.secrets.coder.api_token
  coder_github_app_client_id     = local.secrets.coder.github_app.client_id
  coder_github_app_client_secret = local.secrets.coder.github_app.client_secret
  coder_github_app_install_url   = local.secrets.coder.github_app.install_url

  backstage_enabled               = false
  backstage_coder_token           = try(local.secrets.backstage.coder_token, "")
  backstage_remote_clusters       = {}
  backstage_remote_reader_enabled = false

  onetimesecret_enabled = false

  hermes_agent_enabled          = false
  hermes_openrouter_api_key     = try(local.secrets.hermes.openrouter_api_key, "")
  hermes_telegram_bot_token     = try(local.secrets.hermes.telegram_bot_token, "")
  hermes_api_server_key         = try(local.secrets.hermes.api_server_key, "")
  hermes_telegram_allowed_users = try(local.secrets.hermes.telegram.allowed_users, "")

  verdaccio_enabled  = true
  verdaccio_htpasswd = local.secrets.verdaccio.htpasswd

  # ARC stays off (module default); do not wire github_actions_runners_* here
  # (ADR-027 / scripts/check-gha-runners.sh).

  tailnet_network_name            = local.secrets.tailscale.network_name
  tailscale_operator_enabled      = false
  tailscale_oauth_client_id       = local.secrets.tailscale.oauth_client_id
  tailscale_oauth_client_secret   = local.secrets.tailscale.oauth_client_secret
  tailscale_dnsconfig_enabled     = false
  tailscale_nameserver_cluster_ip = local.tailscale_nameserver_cluster_ip
  tailscale_nameserver_image_tag  = "unstable"

  argocd_restore_from_backup = false
  argocd_enabled             = true
  argocd_ui_enabled          = true
  argocd_root_app_enabled    = var.argocd_root_app_enabled
  argocd_features_profile    = "disaster-recovery-test"
  argocd_github_repo_url     = "https://github.com/vymarkov/k8s-homelab.git"

  argocd_backup_enabled       = false
  argocd_backup_s3_access_key = local.secrets.argocd.backup.s3_access_key
  argocd_backup_s3_secret_key = local.secrets.argocd.backup.s3_secret_key
  argocd_backup_s3_bucket     = ""
  argocd_backup_s3_region     = "us-east-1"
  argocd_backup_s3_endpoint   = ""

  sops_secrets_operator_enabled = true

  network_policies_enabled = false

  # In-cluster Garage for Verdaccio; CNPG uses host Compose Garage via overrides.
  object_storage_enabled           = true
  object_storage_bucket            = "default"
  object_storage_buckets           = ["argocd", "verdaccio", "cnpg"]
  object_storage_access_key_id     = null
  object_storage_secret_access_key = null

  # TF owns Cluster; provision may pass -var cloudnative_pg_enabled=false until CRDs exist.
  cloudnative_pg_enabled    = var.cloudnative_pg_enabled
  postgresql_backup_enabled = true
  postgresql_backup_s3_endpoint = (
    var.postgresql_backup_s3_endpoint != ""
    ? var.postgresql_backup_s3_endpoint
    : "http://host.k3d.internal:19091"
  )
  postgresql_backup_s3_bucket = (
    var.postgresql_backup_s3_bucket != ""
    ? var.postgresql_backup_s3_bucket
    : "cnpg"
  )
  postgresql_backup_s3_access_key       = var.postgresql_backup_s3_access_key
  postgresql_backup_s3_secret_key       = var.postgresql_backup_s3_secret_key
  postgresql_backup_s3_destination_path = var.postgresql_backup_s3_destination_path
  postgresql_restore_from_object_store  = false

  pocketid_oidc_enabled      = false
  pocketid_base_url_override = ""
  pocketid_immich_callback_urls = [
    "http://192.168.8.231:30041/auth/login",
    "app.immich:///oauth-callback",
  ]
  pocketid_coder_callback_urls = [
    "https://coder.tailc64409.ts.net/api/v2/users/oidc/callback",
  ]

  atuin_enabled           = false
  atuin_open_registration = true

  cursor_self_hosted_agents_config = {
    enabled = true
    mode    = "my_machines"
    extra_env = merge(
      local.secrets.cursor.extra_env,
      { KUBE_CONFIG_PATH = "/workspace/kubeconfig" },
    )
    extra_env_restart_on_change = true
    replicas                    = 0
    image                       = "ghcr.io/vymarkov/k8s-homelab/devcontainer:master"
    workspace_repo_url          = "https://github.com/vymarkov/k8s-homelab.git"
    dotfiles_repo_url           = "https://github.com/vymarkov/dotfiles.git"
    pvc = {
      size          = "50Gi"
      storage_class = "local-path"
    }
    namespace = "cursor-agents"
  }

  cursor_self_hosted_agents_api_key         = local.secrets.cursor.api_key
  cursor_self_hosted_agents_github_pat      = local.secrets.cursor.github_token
  cursor_self_hosted_agents_github_username = local.secrets.cursor.github_username
}

module "k8s_recovery" {
  source    = "../../terraform"
  providers = { kubernetes = kubernetes.recovery, helm = helm.recovery }

  env = "k3ddrrec"

  argocd_github_token  = local.secrets.argocd.github_token
  sops_age_private_key = local.secrets.sops_operator.age_private_key
  pocketid_api_token   = local.secrets.pocket_id.api_token

  coder_enabled                  = false
  coder_template_enabled         = false
  coder_external_auth_enabled    = true
  coderd_api_token               = local.secrets.coder.api_token
  coder_github_app_client_id     = local.secrets.coder.github_app.client_id
  coder_github_app_client_secret = local.secrets.coder.github_app.client_secret
  coder_github_app_install_url   = local.secrets.coder.github_app.install_url

  backstage_enabled               = false
  backstage_coder_token           = try(local.secrets.backstage.coder_token, "")
  backstage_remote_clusters       = {}
  backstage_remote_reader_enabled = false

  onetimesecret_enabled = false

  hermes_agent_enabled          = false
  hermes_openrouter_api_key     = try(local.secrets.hermes.openrouter_api_key, "")
  hermes_telegram_bot_token     = try(local.secrets.hermes.telegram_bot_token, "")
  hermes_api_server_key         = try(local.secrets.hermes.api_server_key, "")
  hermes_telegram_allowed_users = try(local.secrets.hermes.telegram.allowed_users, "")

  verdaccio_enabled  = true
  verdaccio_htpasswd = local.secrets.verdaccio.htpasswd

  # ARC stays off (module default); do not wire github_actions_runners_* here
  # (ADR-027 / scripts/check-gha-runners.sh).

  tailnet_network_name            = local.secrets.tailscale.network_name
  tailscale_operator_enabled      = false
  tailscale_oauth_client_id       = local.secrets.tailscale.oauth_client_id
  tailscale_oauth_client_secret   = local.secrets.tailscale.oauth_client_secret
  tailscale_dnsconfig_enabled     = false
  tailscale_nameserver_cluster_ip = local.tailscale_nameserver_cluster_ip
  tailscale_nameserver_image_tag  = "unstable"

  argocd_restore_from_backup = false
  argocd_enabled             = true
  argocd_ui_enabled          = true
  argocd_root_app_enabled    = var.argocd_root_app_enabled
  argocd_features_profile    = "disaster-recovery-test"
  argocd_github_repo_url     = "https://github.com/vymarkov/k8s-homelab.git"

  argocd_backup_enabled       = false
  argocd_backup_s3_access_key = local.secrets.argocd.backup.s3_access_key
  argocd_backup_s3_secret_key = local.secrets.argocd.backup.s3_secret_key
  argocd_backup_s3_bucket     = ""
  argocd_backup_s3_region     = "us-east-1"
  argocd_backup_s3_endpoint   = ""

  sops_secrets_operator_enabled = true

  network_policies_enabled = false

  # In-cluster Garage for Verdaccio; CNPG uses host Compose Garage via overrides.
  object_storage_enabled           = true
  object_storage_bucket            = "default"
  object_storage_buckets           = ["argocd", "verdaccio", "cnpg"]
  object_storage_access_key_id     = null
  object_storage_secret_access_key = null

  # TF owns Cluster; provision may pass -var cloudnative_pg_enabled=false until CRDs exist.
  cloudnative_pg_enabled = var.cloudnative_pg_enabled
  # Recovery target: no backups; restore from the source's object store.
  postgresql_backup_enabled = false
  postgresql_backup_s3_endpoint = (
    var.postgresql_backup_s3_endpoint != ""
    ? var.postgresql_backup_s3_endpoint
    : "http://host.k3d.internal:19091"
  )
  postgresql_backup_s3_bucket = (
    var.postgresql_backup_s3_bucket != ""
    ? var.postgresql_backup_s3_bucket
    : "cnpg"
  )
  postgresql_backup_s3_access_key       = var.postgresql_backup_s3_access_key
  postgresql_backup_s3_secret_key       = var.postgresql_backup_s3_secret_key
  postgresql_backup_s3_destination_path = var.postgresql_backup_s3_destination_path
  postgresql_restore_from_object_store  = true
  postgresql_restore_cluster_name       = "postgresql"
  # postgresql_restore_destination_path intentionally omitted: the module falls
  # back to the shared postgresql_backup_s3_destination_path (keeps bucket
  # overrides consistent).

  pocketid_oidc_enabled      = false
  pocketid_base_url_override = ""
  pocketid_immich_callback_urls = [
    "http://192.168.8.231:30041/auth/login",
    "app.immich:///oauth-callback",
  ]
  pocketid_coder_callback_urls = [
    "https://coder.tailc64409.ts.net/api/v2/users/oidc/callback",
  ]

  atuin_enabled           = false
  atuin_open_registration = true

  cursor_self_hosted_agents_config = {
    enabled = true
    mode    = "my_machines"
    extra_env = merge(
      local.secrets.cursor.extra_env,
      { KUBE_CONFIG_PATH = "/workspace/kubeconfig" },
    )
    extra_env_restart_on_change = true
    replicas                    = 0
    image                       = "ghcr.io/vymarkov/k8s-homelab/devcontainer:master"
    workspace_repo_url          = "https://github.com/vymarkov/k8s-homelab.git"
    dotfiles_repo_url           = "https://github.com/vymarkov/dotfiles.git"
    pvc = {
      size          = "50Gi"
      storage_class = "local-path"
    }
    namespace = "cursor-agents"
  }

  cursor_self_hosted_agents_api_key         = local.secrets.cursor.api_key
  cursor_self_hosted_agents_github_pat      = local.secrets.cursor.github_token
  cursor_self_hosted_agents_github_username = local.secrets.cursor.github_username
}
