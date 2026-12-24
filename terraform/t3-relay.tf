# ADR-039: self-hosted T3 Connect relay (fork build, pinned in
# argocd/apps/t3-relay/values.yaml). Off unless t3_relay_enabled. The workload,
# its CNPG Cluster and the Tailscale Ingress are the Argo app app-t3-relay
# (turned on in argocd.tf). Terraform owns the namespace, public config, the
# mint key. Its Pocket ID client t3-code and group t3-relay-users are operator
# CRs (ADR-037, helm/charts/pocket-id-clients).

locals {
  # Same host as the chart's Ingress: t3-relay{{ .Values.global.tsSuffix }}.
  # Both come from local.ts_suffix and local.base_domain, so keep them in sync.
  t3_relay_origin    = "https://t3-relay${local.ts_suffix}.${local.base_domain}"
  t3_relay_client_id = "t3-code"
}

# Dedicated namespace, not platform-apps: the mint private key must not sit in
# a shared namespace without Secret isolation (ADR-019).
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
    OIDC_ISSUER   = local.pocket_id_app_url
    OIDC_AUDIENCE = local.t3_relay_client_id
  }
}

# Ed25519 cloud-mint pair, same format as the fork's gen-keys.sh (PKCS#8 /
# SPKI PEM). TF-seeded Secret (ADR-005 exception, ADR-039): the key lives in
# the Terraform state. A new key means environments probably have to re-link.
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
