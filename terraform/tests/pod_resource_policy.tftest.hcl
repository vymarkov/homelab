# ADR-060: resource-policy labels on the phase 1 namespaces Terraform reaches, and
# no label while the component is off. Plan-only, every provider mocked.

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

run "phase_1_labels" {
  command = plan

  variables {
    sops_secrets_operator_enabled = true
    sops_age_private_key          = "test"
    external_secrets_enabled      = true
    eso_sops_provider_enabled     = true
    secrets_repo_clone_url        = "https://example.test/secrets.git"
    secrets_repo_read_token       = "test"
  }

  assert {
    condition = alltrue([for labels in [
      kubernetes_namespace_v1.eso_sops_provider[0].metadata[0].labels,
      kubernetes_namespace_v1.pocket_id[0].metadata[0].labels,
      kubernetes_namespace_v1.sops[0].metadata[0].labels,
      kubernetes_labels.argocd_resource_policy[0].labels,
      kubernetes_labels.external_secrets_resource_policy[0].labels,
    ] : labels["resource-policy"] == "enforce-resources"])
    error_message = "every phase 1 namespace must carry resource-policy=enforce-resources"
  }
  assert {
    condition = (
      kubernetes_labels.argocd_resource_policy[0].metadata[0].name == "argocd" &&
      kubernetes_labels.external_secrets_resource_policy[0].metadata[0].name == "external-secrets"
    )
    error_message = "the labels must target the chart-created namespaces"
  }
}

run "no_label_without_the_component" {
  command = plan

  variables {
    external_secrets_enabled      = false
    sops_secrets_operator_enabled = false
  }

  assert {
    condition     = length(kubernetes_labels.external_secrets_resource_policy) == 0 && length(kubernetes_namespace_v1.sops) == 0
    error_message = "a disabled component must leave no label resource"
  }
}
