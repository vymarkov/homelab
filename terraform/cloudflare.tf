# ADR-036 — public Atuin via adyanth/cloudflare-operator (Argo
# platform-cloudflare-operator, always on). Terraform only bootstraps:
#   - the operator namespace (always; createNamespace "false" in Argo),
#   - Secret/cloudflare-secrets (token; ADR-005 bootstrap-secret exception),
#   - a WAF custom rule blocking POST /register on the public Atuin host,
#   - the ApplicationSet values that make platform-cloudflare-public-edge
#     render the ClusterTunnel + Atuin TunnelBinding (terraform/argocd.tf).
# Everything except the namespace exists only when cloudflare_api_token is
# set. Unsetting it and applying destroys the public edge (operator finalizer
# deletes the Cloudflare tunnel and DNS). Review the plan; owner-only on prod.

locals {
  cloudflare_operator_namespace = "cloudflare-operator-system"

  # Only whether a token is set; the boolean itself is not secret.
  cloudflare_public_enabled = nonsensitive(
    var.cloudflare_api_token != null &&
    var.cloudflare_api_token != ""
  )

  # atuin on prod, atuin-<env> elsewhere: one label, so Universal SSL (*.<zone>)
  # covers it; a two-level atuin.sandbox.<zone> would need Advanced Certificate Manager.
  atuin_subdomain = var.atuin_public_subdomain != "" ? var.atuin_public_subdomain : "atuin${local.ts_suffix}"

  atuin_public_fqdn = "${local.atuin_subdomain}.${var.public_domain}"

  # Merged into the homelab ApplicationSet git-generator values (ADR-035
  # patch). Git keeps the same keys with "false" / "".
  cloudflare_public_values = {
    cloudflarePublicEnabled = local.cloudflare_public_enabled ? "true" : "false"
    publicDomain            = local.cloudflare_public_enabled ? var.public_domain : ""
    atuinPublicSubdomain    = local.cloudflare_public_enabled ? local.atuin_subdomain : ""
    cloudflareAccountId     = local.cloudflare_public_enabled ? var.cloudflare_account_id : ""
  }

  # Known key, not a list index: adding a second public app later does not
  # re-key this one.
  cloudflare_public_edge = toset(local.cloudflare_public_enabled ? ["atuin"] : [])
}

# Always: the operator always deploys, and the token Secret must be writable on
# the same apply that first sets the token. Finalizer-carrying CRs
# (ClusterTunnel) are cluster-scoped, so they never block this namespace.
resource "kubernetes_namespace_v1" "cloudflare_operator" {
  metadata {
    name = local.cloudflare_operator_namespace
  }
}

resource "kubernetes_secret_v1" "cloudflare_operator_token" {
  for_each = local.cloudflare_public_edge

  metadata {
    name      = "cloudflare-secrets"
    namespace = kubernetes_namespace_v1.cloudflare_operator.metadata[0].name
  }

  data = {
    CLOUDFLARE_API_TOKEN = var.cloudflare_api_token
  }

  lifecycle {
    precondition {
      condition     = var.cloudflare_account_id != "" && var.public_domain != ""
      error_message = "cloudflare_account_id and public_domain are required when cloudflare_api_token is set (ADR-036)."
    }
  }
}

data "cloudflare_zone" "public" {
  for_each = local.cloudflare_public_edge

  filter = {
    name = var.public_domain
  }
}

# The operator cannot own this (CRDs: Tunnel, ClusterTunnel, TunnelBinding,
# AccessTunnel; it only calls tunnel + DNS APIs), so the WAF rule is Terraform.
# Zone entry-point ruleset for the custom-rules phase. Cloudflare allows one
# per zone and phase: if the zone already has custom rules from the dashboard,
# import that ruleset and add this rule to it instead of creating a second one.
resource "cloudflare_ruleset" "atuin_public_waf" {
  for_each = local.cloudflare_public_edge

  zone_id     = data.cloudflare_zone.public[each.key].zone_id
  name        = "k8s-homelab public edge"
  description = "ADR-036: block Atuin sign-up on the public host; register on Tailscale only"
  kind        = "zone"
  phase       = "http_request_firewall_custom"

  rules = [
    {
      ref         = "atuin_public_block_register"
      description = "Block POST /register on ${local.atuin_public_fqdn}"
      expression  = "(http.host eq \"${local.atuin_public_fqdn}\" and http.request.method eq \"POST\" and http.request.uri.path eq \"/register\")"
      action      = "block"
      enabled     = true
    },
  ]

  lifecycle {
    precondition {
      condition     = var.cloudflare_account_id != "" && var.public_domain != ""
      error_message = "cloudflare_account_id and public_domain are required when cloudflare_api_token is set (ADR-036)."
    }
  }
}
