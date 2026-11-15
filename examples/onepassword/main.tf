# Minimal example: consume terraform/ against local k3d with 1Password for
# required inputs. Feature flags that need extra secrets stay at module
# defaults (off). Sensitive values still land in Terraform state.

data "onepassword_vault" "homelab" {
  name = var.onepassword_vault
}

data "onepassword_item" "homelab" {
  vault = data.onepassword_vault.homelab.uuid
  title = var.onepassword_item
}

locals {
  # Custom mapping: flatten native section[].field[] into label => value.
  # Field values are sensitive in the provider schema; wrap only the secret
  # keys when passing into the module. Non-secret labels use nonsensitive().
  op_fields = {
    for f in flatten([
      for s in data.onepassword_item.homelab.section : s.field
    ]) : trimspace(f.label) => trimspace(f.value)
  }
}

module "k8s" {
  source = "../../terraform"

  env = var.env

  tailnet_network_name          = nonsensitive(local.op_fields["tailnet_network_name"])
  tailscale_oauth_client_id     = local.op_fields["tailscale_oauth_client_id"]
  tailscale_oauth_client_secret = local.op_fields["tailscale_oauth_client_secret"]

  tailscale_operator_enabled = true
  # Greenfield: the DNSConfig CRD only exists after the operator Helm release,
  # so keep this off for the first applies (same as examples/complete).
  tailscale_dnsconfig_enabled = false

  # Same as examples/complete: the SOPS Secrets Operator materializes the
  # SopsSecret CRs (Pocket ID DB + encryption, Postgres role) from Git.
  sops_secrets_operator_enabled = true
  sops_age_private_key          = local.op_fields["sops_age_private_key"]

  argocd_enabled          = true
  argocd_ui_enabled       = true
  argocd_features_profile = "k3d"
  argocd_github_token     = local.op_fields["argocd_github_token"]
  argocd_root_app_enabled = var.argocd_root_app_enabled

  pocketid_oidc_enabled = var.pocketid_oidc_enabled
  pocketid_api_token    = local.op_fields["pocketid_api_token"]

  coder_enabled = var.coder_enabled
}
