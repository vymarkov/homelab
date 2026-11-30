# ADR-038: k3d-only T3 Connect relay (fork build). Off unless t3_relay_enabled
# (turn on with a local *_override.tf, see docs/runbooks/t3-relay-k3d.md).
# Never add these resources to terraform/ (prod). The workload, its Tailscale
# Ingress and CNPG Cluster are Argo app app-t3-relay; this file owns what
# must exist first: namespace, public config, mint keys, Pocket ID client.

locals {
  # Same host rule as terraform/locals.tf (ts_suffix "-<env>", base_domain
  # <tailnet>.ts.net) and terraform/pocket-id.tf (pocket_id_app_url).
  t3_relay_origin      = "https://t3-relay-${var.env}.${local.secrets.tailscale.network_name}.ts.net"
  t3_relay_client_id   = "t3-code"
  t3_relay_oidc        = var.t3_relay_enabled && var.pocketid_oidc_enabled
  t3_relay_egress_fqdn = trimspace(var.t3_relay_egress_fqdn)
  t3_relay_egress      = var.t3_relay_enabled && local.t3_relay_egress_fqdn != ""
}

resource "kubernetes_namespace_v1" "t3_relay" {
  count = var.t3_relay_enabled ? 1 : 0

  metadata {
    name = "t3-relay"
  }
}

resource "kubernetes_config_map_v1" "t3_relay_config" {
  count = var.t3_relay_enabled ? 1 : 0

  metadata {
    name      = "t3-relay-config"
    namespace = kubernetes_namespace_v1.t3_relay[0].metadata[0].name
  }

  data = {
    RELAY_PUBLIC_ORIGIN = local.t3_relay_origin
    # The relay compares the token iss to this string exactly.
    OIDC_ISSUER   = module.k8s.pocket_id_app_url
    OIDC_AUDIENCE = local.t3_relay_client_id
  }
}

# Ed25519 cloud-mint pair, same format as the fork's gen-keys.sh (PKCS#8 /
# SPKI PEM). k3d-only TF-seeded Secret (ADR-038): the key lives in this
# local state and dies with t3_relay_enabled = false.
resource "tls_private_key" "t3_relay_mint" {
  count = var.t3_relay_enabled ? 1 : 0

  algorithm = "ED25519"
}

resource "kubernetes_secret_v1" "t3_relay_mint" {
  count = var.t3_relay_enabled ? 1 : 0

  metadata {
    name      = "t3-relay-mint"
    namespace = kubernetes_namespace_v1.t3_relay[0].metadata[0].name
  }

  data = {
    "cloud-mint-private.pem" = tls_private_key.t3_relay_mint[0].private_key_pem
    "cloud-mint-public.pem"  = tls_private_key.t3_relay_mint[0].public_key_pem
  }
}

# Public PKCE client: the apps send Pocket ID's ID token (aud = client id) to
# the relay. Redirects: desktop, CLI loopback, mobile (fork selfhost README).
# The CLI headless sign-in uses Pocket ID's device flow, which needs no redirect.
resource "pocketid_group" "t3_relay_users" {
  count = local.t3_relay_oidc ? 1 : 0

  name          = "t3-relay-users"
  friendly_name = "T3 relay users"

  # After the module's seed group (first-auth 401 race, ADR-006).
  depends_on = [module.k8s]
}

resource "pocketid_client" "t3_relay" {
  count = local.t3_relay_oidc ? 1 : 0

  name         = "T3 Code"
  client_id    = local.t3_relay_client_id
  is_public    = true
  pkce_enabled = true

  callback_urls = [
    "t3code://app/oidc/callback",
    "http://127.0.0.1:34338/callback",
    "t3code://oidc",
  ]
  allowed_user_groups = [pocketid_group.t3_relay_users[0].id]
}

# Operator L3 egress (standalone, no ProxyGroup): ExternalName + tailnet-fqdn.
# DNSConfig (module, when t3_relay_enabled) + coredns-custom ts.net stub map
# that MagicDNS name to the egress proxy. Operator overwrites externalName.
resource "kubernetes_service_v1" "t3_relay_egress" {
  count = local.t3_relay_egress ? 1 : 0

  metadata {
    name      = "t3-relay-egress"
    namespace = kubernetes_namespace_v1.t3_relay[0].metadata[0].name
    annotations = {
      "tailscale.com/tailnet-fqdn" = local.t3_relay_egress_fqdn
    }
  }

  spec {
    type          = "ExternalName"
    external_name = "placeholder"
    port {
      name     = "https"
      port     = 443
      protocol = "TCP"
    }
    port {
      name     = "serve"
      port     = 10443
      protocol = "TCP"
    }
  }

  lifecycle {
    ignore_changes = [spec[0].external_name]
  }
}
