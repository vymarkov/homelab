# ADR-060: bindings for the Pods Terraform installs live with their release
# and stay off until pod_resource_policy_bindings names the service.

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

# Same baseline as plex.tftest.hcl, plus the Terraform-installed services.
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
  tailscale_operator_enabled     = true
  sops_secrets_operator_enabled  = true
  sops_age_private_key           = "AGE-SECRET-KEY-TEST"
  external_secrets_enabled       = true
  eso_sops_provider_enabled      = true
  secrets_repo_clone_url         = "https://git.example.test/secrets.git"
  secrets_repo_read_token        = "test"
}


run "bindings_off_by_default" {
  command = plan

  assert {
    condition     = length(helm_release.argocd[0].values) == 2 && length(helm_release.external_secrets[0].values) == 1
    error_message = "Argo CD and ESO must not get their binding values file by default"
  }
  assert {
    condition     = !yamldecode(helm_release.sops_secrets_operator[0].values[0]).resourcePolicy.enabled
    error_message = "sops-secrets-operator binding must default off"
  }
  assert {
    condition     = !yamldecode(helm_release.eso_sops_provider[0].values[0]).resourcePolicy.enabled
    error_message = "eso-sops-provider binding must default off"
  }
  assert {
    condition     = alltrue([for k, v in yamldecode(helm_release.tailscale_operator[0].values[0]).resourcePolicy : !v.enabled])
    error_message = "Tailscale bindings must default off"
  }
}

run "each_service_opts_in_by_name" {
  command = plan

  variables {
    pod_resource_policy_bindings = ["argocd", "external-secrets", "sops-secrets-operator", "eso-sops-provider", "tailscale-proxy"]
  }

  assert {
    condition     = strcontains(helm_release.argocd[0].values[2], "require-pod-resources-argocd")
    error_message = "argocd must add its extraObjects binding"
  }
  assert {
    condition     = strcontains(helm_release.external_secrets[0].values[1], "require-pod-resources-external-secrets")
    error_message = "external-secrets must add its extraObjects binding"
  }
  assert {
    condition     = yamldecode(helm_release.sops_secrets_operator[0].values[0]).resourcePolicy.enabled
    error_message = "sops-secrets-operator binding must turn on"
  }
  assert {
    condition     = yamldecode(helm_release.eso_sops_provider[0].values[0]).resourcePolicy.enabled
    error_message = "eso-sops-provider binding must turn on"
  }
  assert {
    condition = yamldecode(helm_release.tailscale_operator[0].values[0]).resourcePolicy == {
      operator = { enabled = false }, proxy = { enabled = true }, nameserver = { enabled = false }
    }
    error_message = "only the named Tailscale binding may turn on"
  }
}

run "unknown_service_is_rejected" {
  command = plan

  variables {
    pod_resource_policy_bindings = ["local-path-provisioner"]
  }

  expect_failures = [var.pod_resource_policy_bindings]
}
