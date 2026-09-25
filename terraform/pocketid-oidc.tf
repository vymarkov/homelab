# ADR-006 Layer 3 — Pocket ID OIDC clients via trozz/pocketid.
# Enable only after IdP Healthy with STATIC_API_KEY mounted (see docs/oidc-pocket-id.md).
# Requires provider >= 2.4.0 for Pocket ID >=2.14 client secret creation (Trozz#96/#97).
# Client secret is only available at create time and is stored in Terraform state.

resource "pocketid_group" "immich_users" {
  count = var.pocketid_oidc_enabled ? 1 : 0

  name          = "immich-users"
  friendly_name = "Immich users"
}

resource "pocketid_client" "immich" {
  count = var.pocketid_oidc_enabled ? 1 : 0

  name         = "Immich"
  client_id    = "immich"
  is_public    = false
  pkce_enabled = true

  callback_urls = var.pocketid_immich_callback_urls

  allowed_user_groups = [pocketid_group.immich_users[0].id]
}

output "pocketid_immich_client_id" {
  description = "Pocket ID OIDC client ID for Immich (stable client_id when enabled)"
  value       = var.pocketid_oidc_enabled ? pocketid_client.immich[0].id : null
}

output "pocketid_immich_client_secret" {
  description = "Pocket ID OIDC client secret for Immich (only set at create; sensitive)"
  value       = var.pocketid_oidc_enabled ? pocketid_client.immich[0].client_secret : null
  sensitive   = true
}
