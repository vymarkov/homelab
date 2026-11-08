# Hermes Agent public URL surface + app Secret (ADR-029). Terraform owns
# ConfigMap hermes-config and Secret hermes-leader; workload + chart Ingress
# stay Argo hermes-roster. Namespace: platform-apps (ADR-019). Public Pocket
# ID client — no OIDC Secret.
#
# ADR-005 exception (same class as Verdaccio / GHA runners): OpenRouter,
# Telegram, and API_SERVER_KEY are per-cluster bootstrap material. k3d:
# examples/complete/secrets.enc.yaml hermes.* mapped in main.tf. Prod:
# hermes_* in that cluster's terraform.enc.tfvars. Never Helm values.

locals {
  hermes_dashboard_ts_host = "hermes${local.ts_suffix}"
  hermes_api_ts_host       = "hermes-api${local.ts_suffix}"
  hermes_dashboard_host    = "${local.hermes_dashboard_ts_host}.${var.tailnet_network_name}.ts.net"
  hermes_api_host          = "${local.hermes_api_ts_host}.${var.tailnet_network_name}.ts.net"
  hermes_dashboard_url     = "https://${local.hermes_dashboard_host}"
  hermes_api_url           = "https://${local.hermes_api_host}"
  hermes_dashboard_port    = 9119
  hermes_api_port          = 8642
  hermes_oidc_client_id    = "hermes"
}

resource "kubernetes_config_map_v1" "hermes_config" {
  count = var.hermes_agent_enabled ? 1 : 0

  metadata {
    name      = "hermes-config"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }

  data = {
    OIDC_ISSUER    = local.pocket_id_app_url
    OIDC_CLIENT_ID = local.hermes_oidc_client_id
    DASHBOARD_HOST = local.hermes_dashboard_host
    DASHBOARD_URL  = local.hermes_dashboard_url
    API_HOST       = local.hermes_api_host
    API_URL        = local.hermes_api_url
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
  }

  lifecycle {
    precondition {
      condition = (
        length(var.hermes_openrouter_api_key) > 0 &&
        length(var.hermes_telegram_bot_token) > 0 &&
        length(var.hermes_api_server_key) > 0
      )
      error_message = "hermes_agent_enabled is true but one of hermes_openrouter_api_key, hermes_telegram_bot_token, hermes_api_server_key is empty. k3d: set hermes.* in examples/complete/secrets.enc.yaml. Prod: set hermes_* in that cluster's terraform.enc.tfvars."
    }
  }
}
