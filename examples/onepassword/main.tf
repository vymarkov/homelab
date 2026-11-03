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
    ]) : f.label => f.value
  }
}

module "k8s" {
  source = "../../terraform"

  env = var.env

  cloudflare_api_token          = local.op_fields["cloudflare_api_token"]
  cloudflare_account_id         = nonsensitive(local.op_fields["cloudflare_account_id"])
  cloudflare_zone_id            = nonsensitive(local.op_fields["cloudflare_zone_id"])
  linkding_hostname             = nonsensitive(local.op_fields["linkding_hostname"])
  tailnet_network_name          = nonsensitive(local.op_fields["tailnet_network_name"])
  tailscale_oauth_client_id     = local.op_fields["tailscale_oauth_client_id"]
  tailscale_oauth_client_secret = local.op_fields["tailscale_oauth_client_secret"]
}
