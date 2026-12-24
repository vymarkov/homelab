# ADR-056 T7: the namespace follows argocd_enabled (Reloader lists it), the
# Ingress follows jellyfin_enabled. Plan-only, every provider mocked.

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

run "namespace_without_the_app_flag" {
  command = plan

  variables {
    jellyfin_enabled           = false
    tailscale_operator_enabled = true
  }

  assert {
    condition     = length(kubernetes_namespace_v1.jellyfin) == 1
    error_message = "namespace jellyfin must exist whenever argocd_enabled is true"
  }
  assert {
    condition     = length(kubernetes_ingress_v1.jellyfin_tailscale) == 0
    error_message = "jellyfin_enabled = false must leave no Ingress"
  }
}

run "ingress_with_the_app_flag" {
  command = plan

  variables {
    jellyfin_enabled           = true
    tailscale_operator_enabled = true
  }

  assert {
    condition     = length(kubernetes_ingress_v1.jellyfin_tailscale) == 1
    error_message = "jellyfin_enabled = true must create the Tailscale Ingress"
  }
  assert {
    condition     = !contains(local.pocketid_clients, "jellyfin")
    error_message = "the Jellyfin client lives in the app's own values (ADR-056 decision 1)"
  }
}
