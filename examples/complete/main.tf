# Complete example: consume terraform/ against local k3d with SOPS-encrypted secrets.
# Non-secret config is literal here. Sensitive values come from secrets.enc.yaml

data "sops_file" "secrets" {
  source_file = "${path.module}/secrets.enc.yaml"
}

locals {
  secrets                         = yamldecode(data.sops_file.secrets.raw)
  tailscale_nameserver_cluster_ip = "10.43.0.20"
  # DNSConfig is a cluster singleton (operator). k3d keeps it off until a
  # consumer needs in-cluster *.ts.net (the T3 relay reaches Pocket ID and its
  # own origin that way, ADR-039, or an explicit tailscale_dnsconfig_enabled).
  # Turning t3-relay off drops it again unless that flag stays on.
  k3d_tailscale_dnsconfig = var.tailscale_dnsconfig_enabled || var.t3_relay_enabled
}

module "k8s" {
  source = "../../terraform"

  env = var.env

  argocd_code_revision = "master"

  argocd_github_token = local.secrets.argocd.github_token
  # Dummy SopsSecrets use a separate local age key (ADR-034 exception).
  sops_age_private_key = trimspace(file("${path.module}/secrets/age.key"))
  pocketid_api_token   = local.secrets.pocket_id.api_token

  coder_enabled                  = var.coder_enabled
  coder_template_enabled         = var.coder_template_enabled
  coder_external_auth_enabled    = true
  coderd_api_token               = local.secrets.coder.api_token
  coder_github_app_client_id     = local.secrets.coder.github_app.client_id
  coder_github_app_client_secret = local.secrets.coder.github_app.client_secret
  coder_github_app_install_url   = local.secrets.coder.github_app.install_url

  backstage_enabled               = var.backstage_enabled
  backstage_coder_token           = try(local.secrets.backstage.coder_token, "")
  backstage_remote_clusters       = var.backstage_remote_clusters
  backstage_remote_reader_enabled = var.backstage_remote_reader_enabled

  onetimesecret_enabled = var.onetimesecret_enabled

  # ADR-041: namespace, ConfigMap, Tailscale Ingress and Pocket ID client for
  # Vaultwarden. The workload is the Argo app app-vaultwarden (k3d overlay).
  vaultwarden_enabled = true

  # ADR-056: Tailscale Ingress and Homepage tile for Jellyfin. The workload and its
  # Pocket ID CRs are the Argo app app-jellyfin (k3d overlay, generated sample media).
  jellyfin_enabled = true

  # ADR-057: privileged namespace, Tailscale Ingress and Homepage tile for Plex. The
  # workload is the Argo app app-plex (k3d overlay, generated sample media), on the
  # pod network until the server is claimed.
  plex_enabled = true

  # ADR-043: ConfigMap, Tailscale Ingress, Pocket ID client and S3 Secrets for Forgejo.
  # The workload is the Argo app app-forgejo (k3d overlay). Backup off on k3d (owner
  # decision 2026-12-07); a restore drill turns it on: docs/runbooks/forgejo.md.
  forgejo_enabled        = true
  forgejo_backup_enabled = false
  forgejo_data_bucket    = "forgejo-k3d-data"
  forgejo_backup_bucket  = "forgejo-k3d-backup"

  # ADR-047: ConfigMap litellm-public, Tailscale Ingress and Pocket ID client for
  # LiteLLM. The workload is the Argo app app-litellm (k3d overlay).
  litellm_enabled = true

  hermes_agent_enabled          = false
  hermes_openrouter_api_key     = try(local.secrets.hermes.openrouter_api_key, "")
  hermes_telegram_bot_token     = try(local.secrets.hermes.telegram_bot_token, "")
  hermes_api_server_key         = try(local.secrets.hermes.api_server_key, "")
  hermes_mcp_gateway_key        = try(local.secrets.hermes.mcp_gateway_key, "")
  hermes_mcp_gateway_url        = "http://100.79.19.67:4000/mcp"
  hermes_telegram_allowed_users = try(local.secrets.hermes.telegram.allowed_users, "")

  verdaccio_enabled  = var.verdaccio_enabled
  verdaccio_htpasswd = local.secrets.verdaccio.htpasswd

  github_actions_runners_enabled = var.github_actions_runners_enabled
  gha_runner_github_token        = try(local.secrets.gha_runners.github_token, "")

  tailnet_network_name            = local.secrets.tailscale.network_name
  tailscale_operator_enabled      = true
  tailscale_oauth_client_id       = local.secrets.tailscale.oauth_client_id
  tailscale_oauth_client_secret   = local.secrets.tailscale.oauth_client_secret
  tailscale_dnsconfig_enabled     = local.k3d_tailscale_dnsconfig
  tailscale_nameserver_cluster_ip = local.tailscale_nameserver_cluster_ip
  tailscale_nameserver_image_tag  = "unstable"

  argocd_restore_from_backup = false
  argocd_enabled             = var.argocd_enabled
  argocd_ui_enabled          = true
  argocd_root_app_enabled    = var.argocd_root_app_enabled
  argocd_features_profile    = "k3d"
  argocd_github_repo_url     = "https://github.com/vymarkov/homelab.git"
  # ADR-040: consumer overlay values, off unless set in a local tfvars.
  argocd_overlay_repo_url = var.argocd_overlay_repo_url
  argocd_overlay_revision = var.argocd_overlay_revision
  argocd_overlay_path     = var.argocd_overlay_path
  argocd_overlay_apps     = var.argocd_overlay_apps
  # ADR-039: opt-in T3 relay; the module also turns app-t3-relay on.
  t3_relay_enabled = var.t3_relay_enabled

  argocd_backup_enabled       = false
  argocd_backup_s3_access_key = local.secrets.argocd.backup.s3_access_key
  argocd_backup_s3_secret_key = local.secrets.argocd.backup.s3_secret_key
  argocd_backup_s3_bucket     = ""
  argocd_backup_s3_region     = "us-east-1"
  argocd_backup_s3_endpoint   = ""

  sops_secrets_operator_enabled = false
  external_secrets_enabled      = true
  eso_sops_provider_enabled     = true
  eso_sops_cutover              = false
  secrets_repo_clone_url        = "https://github.com/vymarkov/homelab.git"
  secrets_repo_read_token       = local.secrets.argocd.github_token
  secrets_repo_branch           = "master"
  secrets_repo_path             = "examples/complete/secrets"

  network_policies_enabled = var.network_policies_enabled

  # k3d always deploys Garage; terraform/ keeps object_storage_enabled false.
  object_storage_enabled           = var.object_storage_enabled
  object_storage_bucket            = var.object_storage_bucket
  object_storage_buckets           = var.object_storage_buckets
  object_storage_access_key_id     = var.object_storage_access_key_id
  object_storage_secret_access_key = var.object_storage_secret_access_key

  # GitOps Cluster (platform-cnpg-cluster-helm) + k3d values overlay. Empty
  # postgresql_backup_s3_* so the module fills Garage endpoint/bucket/keys.
  postgresql_backup_enabled = var.postgresql_backup_enabled

  # Public Atuin edge (ADR-036) is opt-in: off unless a `cloudflare` block
  # (api_token, account_id, public_domain) exists in secrets.enc.yaml.
  cloudflare_api_token  = try(local.secrets.cloudflare.api_token, null)
  cloudflare_account_id = try(local.secrets.cloudflare.account_id, "")
  public_domain         = try(local.secrets.cloudflare.public_domain, "")
  # atuin-<env>: one label, so Universal SSL (*.<zone>) covers it; a two-level
  # atuin.sandbox.<zone> would need Advanced Certificate Manager.
  atuin_public_subdomain = "atuin-${var.env}"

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
    image                       = "ghcr.io/vymarkov/homelab/devcontainer:master"
    workspace_repo_url          = "https://github.com/vymarkov/homelab.git"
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

# k3s CoreDNS ts.net stub (ADR-021).
resource "kubernetes_config_map_v1" "coredns_custom" {
  count = local.k3d_tailscale_dnsconfig ? 1 : 0

  metadata {
    name      = "coredns-custom"
    namespace = "kube-system"
  }

  data = {
    "ts.server" = <<-EOT
      ts.net:53 {
        errors
        cache 30
        forward . ${local.tailscale_nameserver_cluster_ip}
      }
    EOT
  }
}
