# ADR-036 / ADR-046: an empty atuin_public_subdomain keeps prod on atuin.<zone>
# and gives every other env atuin-<env>.<zone>. Plan-only, every provider mocked.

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

# Same baseline as jellyfin.tftest.hcl, plus public_domain.
variables {
  tailscale_oauth_client_id      = "test-id"
  tailscale_oauth_client_secret  = "test-secret"
  argocd_enabled                 = true
  base_domain                    = "example.test"
  public_domain                  = "example.test"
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

run "prod_keeps_atuin" {
  command = plan

  variables {
    env = "prod"
  }

  assert {
    condition     = local.atuin_public_fqdn == "atuin.example.test"
    error_message = "prod must keep the public host atuin.<zone>"
  }
}

run "sandbox_gets_env_suffix" {
  command = plan

  variables {
    env = "sandbox"
  }

  assert {
    condition     = local.atuin_public_fqdn == "atuin-sandbox.example.test"
    error_message = "a non-prod env must get atuin-<env>.<zone>"
  }
}

run "explicit_subdomain_wins" {
  command = plan

  variables {
    env                    = "sandbox"
    atuin_public_subdomain = "shell"
  }

  assert {
    condition     = local.atuin_public_fqdn == "shell.example.test"
    error_message = "a set atuin_public_subdomain must be used as is"
  }
}
