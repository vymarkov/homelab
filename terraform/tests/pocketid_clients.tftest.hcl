# ADR-037: which OIDC clients the pocket-id-operator rows render. Plan-only, every
# provider mocked. Run from the repo root:
#   terraform -chdir=terraform init -backend=false && terraform -chdir=terraform test

mock_provider "kubernetes" {}
mock_provider "pocketid" {}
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

# Same baseline as forgejo_s3.tftest.hcl: it keeps the warn-only check blocks quiet
# (a failed check fails a test run). Hermes stays off here (its roster is off).
variables {
  tailscale_oauth_client_id      = "test-id"
  tailscale_oauth_client_secret  = "test-secret"
  argocd_enabled                 = true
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

run "off_renders_nothing" {
  command = plan

  variables {
    pocketid_oidc_enabled = false
    onetimesecret_enabled = true
  }

  assert {
    condition     = length(local.pocketid_clients) == 0
    error_message = "no client may render while pocketid_oidc_enabled is false"
  }
  assert {
    condition     = !contains(local.argocd_app_enable_overrides, "platform-pocket-id-operator") && !contains(local.argocd_app_enable_overrides, "platform-pocket-id-clients")
    error_message = "the operator rows must stay off while pocketid_oidc_enabled is false"
  }
  assert {
    condition     = local.argocd_oidc_config == ""
    error_message = "Argo CD SSO must stay off while pocketid_oidc_enabled is false"
  }
}

run "each_client_follows_its_app_flag" {
  command = plan

  variables {
    pocketid_oidc_enabled = true
    onetimesecret_enabled = true
    t3_relay_enabled      = true
  }

  assert {
    condition     = toset(local.pocketid_clients) == toset(["argocd", "homepage", "onetimesecret", "t3-code"])
    error_message = "clients must be argocd, homepage (always) and the apps whose own flag is on"
  }
  assert {
    condition     = contains(local.argocd_app_enable_overrides, "platform-pocket-id-operator") && contains(local.argocd_app_enable_overrides, "platform-pocket-id-clients")
    error_message = "pocketid_oidc_enabled must enable both operator rows"
  }
  assert {
    condition     = strcontains(local.argocd_oidc_config, "$argocd-oidc:client_secret") && !strcontains(local.argocd_oidc_config, "oidc.pocketid")
    error_message = "Argo CD must read its client secret from Secret argocd-oidc"
  }
}
