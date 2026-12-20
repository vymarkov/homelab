# Hermes Agent public URL surface + app Secret (ADR-029). Terraform owns
# ConfigMap hermes-config and Secret hermes-leader; workload + chart Ingress
# stay Argo hermes-roster. Namespace: platform-apps (ADR-019). Public Pocket
# ID client — no OIDC Secret.
#
# ADR-005 exception (same class as Verdaccio / GHA runners): OpenRouter,
# Telegram, API_SERVER_KEY, and the LiteLLM MCP gateway key are per-cluster
# bootstrap material. k3d: examples/complete/secrets.enc.yaml hermes.* mapped
# in main.tf. Prod: hermes_* in that cluster's tfvars (private homelab-infra
# repo). Never Helm values.

locals {
  hermes_dashboard_ts_host = "hermes${local.ts_suffix}"
  hermes_api_ts_host       = "hermes-api${local.ts_suffix}"
  hermes_dashboard_host    = "${local.hermes_dashboard_ts_host}.${local.base_domain}"
  hermes_api_host          = "${local.hermes_api_ts_host}.${local.base_domain}"
  hermes_dashboard_url     = "https://${local.hermes_dashboard_host}"
  hermes_api_url           = "https://${local.hermes_api_host}"
  hermes_dashboard_port    = 9119
  hermes_api_port          = 8642
  hermes_oidc_client_id    = "hermes"

  # Workload toggle is roster YAML (not features.yaml). ApplicationSet
  # hermes-roster selects matchLabels enabled=true on these files.
  hermes_roster_dir = "${path.module}/../argocd/apps/hermes-agent/roster"
  hermes_roster_entries = [
    for f in fileset(local.hermes_roster_dir, "*.yaml") :
    yamldecode(file("${local.hermes_roster_dir}/${f}"))
  ]
  hermes_roster_enabled = length([
    for e in local.hermes_roster_entries : e
    if try(tostring(e.enabled), "") == "true"
  ]) > 0
}

# Roster-vs-flag mismatch: warn only (same idea as verdaccio_profile). Hermes
# is not in features.yaml; disable both hermes_agent_enabled and roster
# enabled flags together. A failed check does not block plan.
check "hermes_roster" {
  assert {
    condition     = var.hermes_agent_enabled == local.hermes_roster_enabled
    error_message = "hermes_agent_enabled (${var.hermes_agent_enabled}) disagrees with argocd/apps/hermes-agent/roster/*.yaml enabled=true (${local.hermes_roster_enabled}). Workload is Argo hermes-roster; ConfigMap/Secret are Terraform."
  }
}

# Warn-only (ADR-006 Layer 3): hermes-config still gets OIDC_* when Hermes is
# on; the public Pocket ID client is created only with pocketid_oidc_enabled.
# Do not fail plan — greenfield applies Hermes TF before OIDC Layer 3.
check "hermes_oidc_layer" {
  assert {
    condition     = !var.hermes_agent_enabled || var.pocketid_oidc_enabled
    error_message = "hermes_agent_enabled is true but pocketid_oidc_enabled is false: hermes-config has OIDC_* but Pocket ID client hermes is not created yet (ADR-006 Layer 3)."
  }
}

resource "kubernetes_config_map_v1" "hermes_config" {
  count = var.hermes_agent_enabled ? 1 : 0

  metadata {
    name      = "hermes-config"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }

  data = {
    OIDC_ISSUER            = local.pocket_id_app_url
    OIDC_CLIENT_ID         = local.hermes_oidc_client_id
    DASHBOARD_HOST         = local.hermes_dashboard_host
    DASHBOARD_URL          = local.hermes_dashboard_url
    API_HOST               = local.hermes_api_host
    API_URL                = local.hermes_api_url
    TELEGRAM_ALLOWED_USERS = var.hermes_telegram_allowed_users
  }
}

resource "kubernetes_secret_v1" "hermes_leader" {
  count = var.hermes_agent_enabled ? 1 : 0

  metadata {
    name      = "hermes-leader"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }

  data = {
    OPENROUTER_API_KEY = var.hermes_openrouter_api_key
    TELEGRAM_BOT_TOKEN = var.hermes_telegram_bot_token
    API_SERVER_KEY     = var.hermes_api_server_key
    MCP_GATEWAY_KEY    = var.hermes_mcp_gateway_key
  }

  lifecycle {
    precondition {
      condition = (
        length(var.hermes_openrouter_api_key) > 0 &&
        length(var.hermes_telegram_bot_token) > 0 &&
        length(var.hermes_api_server_key) > 0 &&
        length(var.hermes_mcp_gateway_key) > 0
      )
      error_message = "hermes_agent_enabled is true but one of hermes_openrouter_api_key, hermes_telegram_bot_token, hermes_api_server_key, hermes_mcp_gateway_key is empty. k3d: set hermes.* in examples/complete/secrets.enc.yaml. Prod: set hermes_* in that cluster's tfvars (private homelab-infra repo)."
    }
  }
}
