# Forgejo S3 wiring (ADR-043): Garage vs external endpoint, TLS, region, bucket checks.
# Plan-only with every provider mocked (no cluster, no network). Run from the repo root:
#   terraform -chdir=terraform init -backend=false && terraform -chdir=terraform test
# Generated Garage keys (random_id) are not asserted: they are unknown at plan.

mock_provider "kubernetes" {}
mock_provider "helm" {}
mock_provider "random" {}
mock_provider "tailscale" {}
mock_provider "aws" {}
mock_provider "pocketid" {}
mock_provider "coderd" {}
mock_provider "argocd" {}
mock_provider "cloudflare" {}
mock_provider "tls" {}

# The module is the test root here, and a root module may not output sensitive values;
# the Cursor module's outputs derive from sensitive inputs (pre-existing). Not under test.
override_module {
  target = module.cursor_self_hosted_agents
  outputs = {
    deploy             = false
    enabled_incomplete = false
    namespace          = "cursor-agents"
    machine_names      = []
  }
}

# Baseline that keeps the repo's warn-only check blocks quiet (a failed check fails a test
# run): the Argo overlays enable Verdaccio, so its flag and S3 settings follow; the Hermes
# flag follows its roster files (dummy keys, Pocket ID on); Garage is on with the buckets
# the other features expect. Forgejo variables are set per run.
variables {
  tailscale_oauth_client_id      = "test-id"
  tailscale_oauth_client_secret  = "test-secret"
  argocd_enabled                 = true
  pocketid_oidc_enabled          = true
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
  hermes_agent_enabled           = true
  hermes_openrouter_api_key      = "test"
  hermes_telegram_bot_token      = "test"
  hermes_api_server_key          = "test"
  forgejo_enabled                = true
}

run "garage_default" {
  command = plan

  variables {
    forgejo_backup_enabled = true
  }

  assert {
    condition     = kubernetes_config_map_v1.forgejo_s3_config[0].data["MINIO_ENDPOINT"] == "garage.garage.svc.cluster.local:3900"
    error_message = "Garage endpoint must be host:port without a scheme."
  }
  assert {
    condition     = kubernetes_config_map_v1.forgejo_s3_config[0].data["MINIO_USE_SSL"] == "false"
    error_message = "Garage is plain HTTP in the cluster: MINIO_USE_SSL must be false."
  }
  assert {
    condition     = kubernetes_config_map_v1.forgejo_s3_config[0].data["MINIO_LOCATION"] == "garage" && kubernetes_config_map_v1.forgejo_s3_config[0].data["MINIO_BUCKET"] == "forgejo-data"
    error_message = "Garage region and data bucket."
  }
  assert {
    condition = (
      kubernetes_secret_v1.forgejo_backup_s3[0].data["AWS_ENDPOINT_URL"] == "http://garage.garage.svc.cluster.local:3900"
      && kubernetes_secret_v1.forgejo_backup_s3[0].data["AWS_DEFAULT_REGION"] == "garage"
      && kubernetes_secret_v1.forgejo_backup_s3[0].data["BUCKET"] == "forgejo-backup"
    )
    error_message = "Backup Secret keeps the full Garage URL, the region and the backup bucket."
  }
}

run "external_https_defaults_region_to_auto" {
  command = plan

  variables {
    forgejo_s3_endpoint          = "https://acct.r2.cloudflarestorage.com"
    forgejo_s3_access_key_id     = "test-key-id"
    forgejo_s3_secret_access_key = "test-secret-key"
    forgejo_backup_enabled       = true
  }

  assert {
    condition = (
      kubernetes_config_map_v1.forgejo_s3_config[0].data["MINIO_ENDPOINT"] == "acct.r2.cloudflarestorage.com"
      && kubernetes_config_map_v1.forgejo_s3_config[0].data["MINIO_USE_SSL"] == "true"
      && kubernetes_config_map_v1.forgejo_s3_config[0].data["MINIO_LOCATION"] == "auto"
    )
    error_message = "External https endpoint: scheme stripped, TLS on, region auto."
  }
  assert {
    condition = (
      kubernetes_secret_v1.forgejo_s3[0].data["MINIO_ACCESS_KEY_ID"] == "test-key-id"
      && kubernetes_secret_v1.forgejo_s3[0].data["MINIO_SECRET_ACCESS_KEY"] == "test-secret-key"
      && kubernetes_secret_v1.forgejo_backup_s3[0].data["AWS_ACCESS_KEY_ID"] == "test-key-id"
    )
    error_message = "Both Secrets take the external keys."
  }
  assert {
    condition = (
      kubernetes_secret_v1.forgejo_backup_s3[0].data["AWS_ENDPOINT_URL"] == "https://acct.r2.cloudflarestorage.com"
      && kubernetes_secret_v1.forgejo_backup_s3[0].data["AWS_DEFAULT_REGION"] == "auto"
    )
    error_message = "Backup Secret keeps the scheme in the URL."
  }
}

run "external_http_with_port_and_region" {
  command = plan

  variables {
    forgejo_s3_endpoint          = "http://minio.example.internal:9000"
    forgejo_s3_region            = "eu-test-1"
    forgejo_s3_access_key_id     = "test-key-id"
    forgejo_s3_secret_access_key = "test-secret-key"
  }

  assert {
    condition = (
      kubernetes_config_map_v1.forgejo_s3_config[0].data["MINIO_ENDPOINT"] == "minio.example.internal:9000"
      && kubernetes_config_map_v1.forgejo_s3_config[0].data["MINIO_USE_SSL"] == "false"
      && kubernetes_config_map_v1.forgejo_s3_config[0].data["MINIO_LOCATION"] == "eu-test-1"
    )
    error_message = "http endpoint keeps host:port, TLS off, explicit region wins."
  }
  assert {
    condition     = length(kubernetes_secret_v1.forgejo_backup_s3) == 0
    error_message = "Backup Secret only with forgejo_backup_enabled."
  }
}

run "disabled_creates_nothing" {
  command = plan

  variables {
    forgejo_enabled        = false
    forgejo_backup_enabled = true
  }

  assert {
    condition = (
      length(kubernetes_secret_v1.forgejo_s3) == 0
      && length(kubernetes_secret_v1.forgejo_backup_s3) == 0
      && length(kubernetes_config_map_v1.forgejo_public) == 0
    )
    error_message = "forgejo_enabled = false creates no Forgejo object."
  }
}

# --- guards ---------------------------------------------------------------

run "endpoint_without_keys_is_rejected" {
  command = plan

  variables {
    forgejo_s3_endpoint = "https://acct.r2.cloudflarestorage.com"
  }

  expect_failures = [
    var.forgejo_s3_access_key_id,
    var.forgejo_s3_secret_access_key,
  ]
}

run "endpoint_with_a_path_is_rejected" {
  command = plan

  variables {
    forgejo_s3_endpoint          = "https://acct.r2.cloudflarestorage.com/bucket"
    forgejo_s3_access_key_id     = "test-key-id"
    forgejo_s3_secret_access_key = "test-secret-key"
  }

  expect_failures = [var.forgejo_s3_endpoint]
}

run "forgejo_without_any_s3_is_rejected" {
  command = plan

  variables {
    object_storage_enabled = false
  }

  expect_failures = [kubernetes_config_map_v1.forgejo_public]
}

run "garage_bucket_missing_from_the_list_is_rejected" {
  command = plan

  variables {
    object_storage_buckets = ["argocd", "verdaccio", "forgejo-backup"]
  }

  expect_failures = [kubernetes_config_map_v1.forgejo_s3_config]
}

run "invalid_bucket_name_is_rejected" {
  command = plan

  variables {
    forgejo_data_bucket   = "Forgejo_Data"
    forgejo_backup_bucket = "x"
  }

  expect_failures = [
    var.forgejo_data_bucket,
    var.forgejo_backup_bucket,
  ]
}

# nullable = false: a wrapper passing null gets the default, not a type error.
run "null_flags_fall_back_to_defaults" {
  command = plan

  variables {
    forgejo_enabled        = null
    forgejo_backup_enabled = null
  }

  assert {
    condition = (
      length(kubernetes_config_map_v1.forgejo_public) == 0
      && length(kubernetes_secret_v1.forgejo_s3) == 0
      && length(kubernetes_secret_v1.forgejo_backup_s3) == 0
    )
    error_message = "null flags mean the default (false): no Forgejo object."
  }
}

run "null_buckets_fall_back_to_defaults" {
  command = plan

  variables {
    forgejo_backup_enabled = true
    forgejo_data_bucket    = null
    forgejo_backup_bucket  = null
  }

  assert {
    condition = (
      kubernetes_config_map_v1.forgejo_s3_config[0].data["MINIO_BUCKET"] == "forgejo-data"
      && kubernetes_secret_v1.forgejo_backup_s3[0].data["BUCKET"] == "forgejo-backup"
    )
    error_message = "null buckets mean the default names."
  }
}
