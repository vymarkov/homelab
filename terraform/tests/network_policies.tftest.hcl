# ADR-058: the Playwright MCP allow rule follows network_policies_enabled alone
# and admits only LiteLLM. Plan-only, every provider mocked.

mock_provider "kubernetes" {}
mock_provider "helm" {}
mock_provider "random" {}
mock_provider "tailscale" {}
mock_provider "aws" {}
mock_provider "coderd" {}
mock_provider "argocd" {}
mock_provider "cloudflare" {}
mock_provider "tls" {}

override_module {
  target = module.cursor_self_hosted_agents
  outputs = {
    deploy             = false
    enabled_incomplete = false
    namespace          = "cursor-agents"
    machine_names      = []
  }
}

# Same baseline as pocketid_clients.tftest.hcl.
variables {
  tailscale_oauth_client_id      = "test-id"
  tailscale_oauth_client_secret  = "test-secret"
  argocd_enabled                 = true
  base_domain                    = "example.test"
  pocketid_api_token             = "00000000-0000-0000-0000-000000000000"
  object_storage_enabled         = true
  object_storage_bucket          = "argocd"
  object_storage_buckets         = ["argocd", "verdaccio", "forgejo-data", "forgejo-backup"]
  postgresql_backup_enabled      = false
  verdaccio_enabled              = true
  verdaccio_htpasswd             = "test:$2y$05$testtesttesttesttesttu"
  verdaccio_s3_endpoint          = "http://s3.test"
  verdaccio_s3_region            = "test"
  verdaccio_s3_bucket            = "verdaccio"
  verdaccio_s3_access_key_id     = "test"
  verdaccio_s3_secret_access_key = "test"
  github_actions_runners_enabled = true
  gha_runner_github_token        = "test"
}

run "no_policy_by_default" {
  command = plan

  assert {
    condition     = length(kubernetes_network_policy_v1.playwright_mcp_allow_ingress) == 0
    error_message = "default flag must create no policy"
  }
}

run "litellm_only_when_enabled" {
  command = plan

  variables {
    network_policies_enabled = true
  }

  assert {
    condition = kubernetes_network_policy_v1.playwright_mcp_allow_ingress[0].spec[0].pod_selector[0].match_labels == tomap({
      "app.kubernetes.io/instance" = "app-playwright-mcp"
    })
    error_message = "must select the browser pod"
  }
  assert {
    condition = (
      length(kubernetes_network_policy_v1.playwright_mcp_allow_ingress[0].spec[0].ingress) == 1 &&
      length(kubernetes_network_policy_v1.playwright_mcp_allow_ingress[0].spec[0].ingress[0].from) == 1 &&
      kubernetes_network_policy_v1.playwright_mcp_allow_ingress[0].spec[0].ingress[0].from[0].pod_selector[0].match_labels == tomap({
        "app.kubernetes.io/instance" = "app-litellm"
        "app.kubernetes.io/name"     = "litellm"
      }) &&
      length(kubernetes_network_policy_v1.playwright_mcp_allow_ingress[0].spec[0].ingress[0].from[0].namespace_selector) == 0
    )
    error_message = "must admit only LiteLLM pods of the same namespace"
  }
  assert {
    condition = (
      length(kubernetes_network_policy_v1.playwright_mcp_allow_ingress[0].spec[0].ingress[0].ports) == 1 &&
      kubernetes_network_policy_v1.playwright_mcp_allow_ingress[0].spec[0].ingress[0].ports[0].protocol == "TCP" &&
      tostring(kubernetes_network_policy_v1.playwright_mcp_allow_ingress[0].spec[0].ingress[0].ports[0].port) == "8931"
    )
    error_message = "must admit TCP 8931 only"
  }
}
