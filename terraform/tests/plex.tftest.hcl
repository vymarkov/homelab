# ADR-057 T4: namespace and Ingress both follow plex_enabled. Plan-only, every
# provider mocked.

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

run "nothing_without_the_app_flag" {
  command = plan

  variables {
    plex_enabled               = false
    tailscale_operator_enabled = true
  }

  assert {
    condition     = length(kubernetes_namespace_v1.plex) == 0
    error_message = "plex_enabled = false must leave no privileged namespace"
  }
  assert {
    condition     = length(kubernetes_ingress_v1.plex_tailscale) == 0
    error_message = "plex_enabled = false must leave no Ingress"
  }
}

run "namespace_and_ingress_with_the_app_flag" {
  command = plan

  variables {
    plex_enabled               = true
    tailscale_operator_enabled = true
  }

  assert {
    condition     = kubernetes_namespace_v1.plex[0].metadata[0].labels["pod-security.kubernetes.io/enforce"] == "privileged"
    error_message = "namespace plex must be PodSecurity privileged (host networking)"
  }
  assert {
    condition     = length(kubernetes_ingress_v1.plex_tailscale) == 1
    error_message = "plex_enabled = true must create the Tailscale Ingress"
  }
}
