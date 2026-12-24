# ADR-037: which OIDC clients the pocket-id-clients row renders (always on). Plan-only, every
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

run "each_client_follows_its_app_flag" {
  command = plan

  variables {
    onetimesecret_enabled = true
    litellm_enabled       = true
  }

  # The chart only holds the apps whose own chart cannot carry the CR; the
  # others render theirs from their own values (onetimesecret here) or the
  # wrapper chart (litellm, helm/charts/litellm).
  assert {
    condition     = toset(local.pocketid_clients) == toset(["argocd", "homepage"])
    error_message = "the central chart lists argocd and homepage (always) plus hermes when on"
  }
  assert {
    condition     = strcontains(local.argocd_oidc_config, "$argocd-oidc:client_secret") && !strcontains(local.argocd_oidc_config, "oidc.pocketid")
    error_message = "Argo CD must read its client secret from Secret argocd-oidc"
  }
  assert {
    condition     = !contains(local.argocd_app_enable_overrides, "platform-pocket-id-operator")
    error_message = "the operator rows are on in Git (ADR-037); Terraform must not enable them"
  }
}

run "adoption_switch_reaches_the_applicationset" {
  command = plan

  variables {
    pocketid_adopt_existing_secrets = true
  }

  assert {
    condition     = strcontains(local.argocd_root_kustomize_patches[0].patch, "\"pocketIdStoreClientSecret\": \"false\"")
    error_message = "pocketid_adopt_existing_secrets must set pocketIdStoreClientSecret to \"false\""
  }
}
