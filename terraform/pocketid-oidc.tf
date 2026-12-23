# ADR-006 Layer 3 — Pocket ID OIDC clients via pocket-id/pocketid (ADR-055).
# Enable only after IdP Healthy with STATIC_API_KEY mounted (see docs/oidc-pocket-id.md).
# Requires provider >= 2.4.0 for Pocket ID >=2.14 client secret creation (Trozz#96/#97).
# Client secret is only available at create time and is stored in Terraform state.
#
# Pocket ID creates the STATIC_API_KEY admin user on first successful auth
# (initStaticApiKeyUser). Parallel first-time creates race on that fixed user ID
# and return HTTP 401 "You are not signed in". Seed via immich_users; every other
# pocketid_group depends_on it so only one request does the create.

resource "pocketid_group" "immich_users" {
  count = var.pocketid_oidc_enabled ? 1 : 0

  name          = "immich-users"
  friendly_name = "Immich users"
}

# Immich is not part of this module any more (ADR-034, #123). The removed
# block drops pocketid_client.immich from state without destroying the live
# client, so an existing Immich login keeps working; the consumer manages it
# from now on (or deletes it by hand). Group immich-users stays: it is the
# serialised first create (see above) and keeps its members.
removed {
  from = pocketid_client.immich

  lifecycle {
    destroy = false
  }
}

resource "pocketid_group" "coder_users" {
  count = var.pocketid_oidc_enabled ? 1 : 0

  name          = "coder-users"
  friendly_name = "Coder users"

  depends_on = [pocketid_group.immich_users]
}

resource "pocketid_client" "coder" {
  count = var.pocketid_oidc_enabled ? 1 : 0

  name         = "Coder"
  client_id    = "coder"
  is_public    = false
  pkce_enabled = true

  callback_urls       = ["${local.coder_access_url}/api/v2/users/oidc/callback"]
  allowed_user_groups = [pocketid_group.coder_users[0].id]
}

# Seed Secret/coder-oidc on the cluster that owns Coder + Layer 3 (ADR-005
# exception — multi-cluster scales without Git SopsSecret edits). Helm still
# uses secretKeyRef name coder-oidc keys client_id / client_secret.
resource "kubernetes_secret_v1" "coder_oidc" {
  count = var.pocketid_oidc_enabled && var.coder_enabled ? 1 : 0

  metadata {
    name      = "coder-oidc"
    namespace = kubernetes_namespace_v1.coder[0].metadata[0].name
  }

  data = {
    client_id     = pocketid_client.coder[0].id
    client_secret = pocketid_client.coder[0].client_secret
  }

  depends_on = [pocketid_client.coder]
}

output "pocketid_coder_client_id" {
  description = "Pocket ID OIDC client ID for Coder (stable client_id when enabled)"
  value       = var.pocketid_oidc_enabled ? pocketid_client.coder[0].id : null
}

output "pocketid_coder_client_secret" {
  description = "Pocket ID OIDC client secret for Coder (only set at create; sensitive). Prefer Secret/coder-oidc over this output."
  value       = var.pocketid_oidc_enabled ? pocketid_client.coder[0].client_secret : null
  sensitive   = true
}

resource "pocketid_group" "argocd_admins" {
  count = var.pocketid_oidc_enabled && var.argocd_enabled ? 1 : 0

  name          = "argocd-admins"
  friendly_name = "Argo CD admins"

  depends_on = [pocketid_group.immich_users]
}

resource "pocketid_client" "argocd" {
  count = var.pocketid_oidc_enabled && var.argocd_enabled ? 1 : 0

  name         = "Argo CD"
  client_id    = "argocd"
  is_public    = false
  pkce_enabled = true

  callback_urls = [
    "${local.argocd_url}/auth/callback",
    "http://localhost:8085/auth/callback",
  ]
  logout_callback_urls = [local.argocd_url]

  allowed_user_groups = [pocketid_group.argocd_admins[0].id]
}

resource "pocketid_group" "homepage_users" {
  count = var.pocketid_oidc_enabled ? 1 : 0

  name          = "homepage-users"
  friendly_name = "Homepage users"

  depends_on = [pocketid_group.immich_users]
}

resource "pocketid_client" "homepage" {
  count = var.pocketid_oidc_enabled ? 1 : 0

  name         = "Homepage"
  client_id    = "homepage"
  is_public    = false
  pkce_enabled = true

  callback_urls       = ["${local.homepage_url}/api/auth/callback/homepage-oidc"]
  allowed_user_groups = [pocketid_group.homepage_users[0].id]
}

# ADR-005 exception, same as Secret/coder-oidc: the provider returns the
# client secret only at create time, so Terraform seeds it. The Homepage
# Deployment reads secretKeyRef homepage-oidc keys client_id / client_secret.
resource "kubernetes_secret_v1" "homepage_oidc" {
  count = var.pocketid_oidc_enabled ? 1 : 0

  metadata {
    name      = "homepage-oidc"
    namespace = kubernetes_namespace_v1.homepage.metadata[0].name
  }

  data = {
    client_id     = pocketid_client.homepage[0].id
    client_secret = pocketid_client.homepage[0].client_secret
  }

  depends_on = [pocketid_client.homepage]
}

resource "pocketid_group" "backstage_users" {
  count = var.pocketid_oidc_enabled && var.backstage_enabled ? 1 : 0

  name          = "backstage-users"
  friendly_name = "Backstage users"

  depends_on = [pocketid_group.immich_users]
}

# Backstage's OIDC module (openid-client) sends S256 PKCE by default.
resource "pocketid_client" "backstage" {
  count = var.pocketid_oidc_enabled && var.backstage_enabled ? 1 : 0

  name         = "Backstage"
  client_id    = "backstage"
  is_public    = false
  pkce_enabled = true

  callback_urls       = ["${local.backstage_url}/api/auth/oidc/handler/frame"]
  allowed_user_groups = [pocketid_group.backstage_users[0].id]
}

# ADR-005 exception, same as Secret/coder-oidc: the provider returns the
# client secret only at create time, so Terraform seeds it. The Backstage
# Helm values read secretKeyRef backstage-oidc keys client_id / client_secret.
resource "kubernetes_secret_v1" "backstage_oidc" {
  count = var.pocketid_oidc_enabled && var.backstage_enabled ? 1 : 0

  metadata {
    name      = "backstage-oidc"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }

  data = {
    client_id     = pocketid_client.backstage[0].id
    client_secret = pocketid_client.backstage[0].client_secret
  }

  depends_on = [pocketid_client.backstage]
}

resource "pocketid_group" "onetimesecret_users" {
  count = var.pocketid_oidc_enabled && var.onetimesecret_enabled ? 1 : 0

  name          = "onetimesecret-users"
  friendly_name = "OneTimeSecret users"

  depends_on = [pocketid_group.immich_users]
}

# oauth2-proxy sidecar (ADR-028). Pocket ID still requires PKCE on this client.
resource "pocketid_client" "onetimesecret" {
  count = var.pocketid_oidc_enabled && var.onetimesecret_enabled ? 1 : 0

  name         = "OneTimeSecret"
  client_id    = "onetimesecret"
  is_public    = false
  pkce_enabled = true

  callback_urls       = ["${local.onetimesecret_url}/oauth2/callback"]
  allowed_user_groups = [pocketid_group.onetimesecret_users[0].id]
}

resource "random_password" "onetimesecret_oauth2_proxy_cookie" {
  count = var.pocketid_oidc_enabled && var.onetimesecret_enabled ? 1 : 0

  length  = 32
  special = false
}

# ADR-005 exception, same as Secret/coder-oidc: the provider returns the
# client secret only at create time, so Terraform seeds it. oauth2-proxy
# reads secretKeyRef onetimesecret-oidc keys client_id / client_secret /
# cookie_secret.
resource "kubernetes_secret_v1" "onetimesecret_oidc" {
  count = var.pocketid_oidc_enabled && var.onetimesecret_enabled ? 1 : 0

  metadata {
    name      = "onetimesecret-oidc"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }

  data = {
    client_id     = pocketid_client.onetimesecret[0].id
    client_secret = pocketid_client.onetimesecret[0].client_secret
    cookie_secret = random_password.onetimesecret_oauth2_proxy_cookie[0].result
  }

  depends_on = [pocketid_client.onetimesecret]
}

resource "pocketid_group" "vaultwarden_users" {
  count = var.pocketid_oidc_enabled && var.vaultwarden_enabled ? 1 : 0

  name          = "vaultwarden-users"
  friendly_name = "Vaultwarden users"

  depends_on = [pocketid_group.immich_users]
}

# Confidential client (ADR-041 D8). SSO_ONLY=true and SSO_SIGNUPS_ALLOWED=true,
# so membership of vaultwarden-users is the only signup gate: keep it small.
# Members must have a verified email in Pocket ID or Vaultwarden rejects them.
resource "pocketid_client" "vaultwarden" {
  count = var.pocketid_oidc_enabled && var.vaultwarden_enabled ? 1 : 0

  name         = "Vaultwarden"
  client_id    = "vaultwarden"
  is_public    = false
  pkce_enabled = true

  callback_urls       = ["${local.vaultwarden_url}/identity/connect/oidc-signin"]
  allowed_user_groups = [pocketid_group.vaultwarden_users[0].id]
}

# ADR-005 exception, same as Secret/coder-oidc: the provider returns the client
# secret only at create time, so Terraform seeds it. The workload reads
# secretKeyRef vaultwarden-oidc keys client_id / client_secret.
resource "kubernetes_secret_v1" "vaultwarden_oidc" {
  count = var.pocketid_oidc_enabled && var.vaultwarden_enabled && var.argocd_enabled ? 1 : 0

  metadata {
    name      = "vaultwarden-oidc"
    namespace = kubernetes_namespace_v1.vaultwarden[0].metadata[0].name
  }

  data = {
    client_id     = pocketid_client.vaultwarden[0].id
    client_secret = pocketid_client.vaultwarden[0].client_secret
  }

  depends_on = [pocketid_client.vaultwarden]
}

resource "pocketid_group" "forgejo_users" {
  count = var.pocketid_oidc_enabled && var.forgejo_enabled ? 1 : 0

  name          = "forgejo-users"
  friendly_name = "Forgejo users"

  depends_on = [pocketid_group.immich_users]
}

# Confidential client (ADR-043 D7). Forgejo auto-registers accounts on first login, so
# membership of forgejo-users is the only signup gate: keep it small. The callback is
# /user/oauth2/<auth source name>/callback; the source is named "pocket-id" in the chart
# values, and renaming it breaks both this URL and existing logins. PKCE stays off: the
# Forgejo OIDC client does not document sending it, and a client that does not require
# PKCE also accepts requests that carry it.
resource "pocketid_client" "forgejo" {
  count = var.pocketid_oidc_enabled && var.forgejo_enabled ? 1 : 0

  name         = "Forgejo"
  client_id    = "forgejo"
  is_public    = false
  pkce_enabled = false

  callback_urls       = ["${local.forgejo_url}/user/oauth2/pocket-id/callback"]
  allowed_user_groups = [pocketid_group.forgejo_users[0].id]
}

# ADR-005 exception, same as Secret/coder-oidc and vaultwarden-oidc: the provider returns
# the client secret only at create time, so Terraform seeds it. The chart reads
# gitea.oauth[0].existingSecret keys `key` and `secret`.
resource "kubernetes_secret_v1" "forgejo_oidc" {
  count = var.pocketid_oidc_enabled && var.forgejo_enabled && var.argocd_enabled ? 1 : 0

  metadata {
    name      = "forgejo-oidc"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }

  data = {
    key    = pocketid_client.forgejo[0].id
    secret = pocketid_client.forgejo[0].client_secret
  }

  depends_on = [pocketid_client.forgejo]
}

# Membership of litellm-admins is the only sign-in gate for the LiteLLM Admin UI
# (ADR-047 D15); who is proxy admin is PROXY_ADMIN_ID in Secret litellm.
resource "pocketid_group" "litellm_admins" {
  count = var.pocketid_oidc_enabled && var.litellm_enabled ? 1 : 0

  name          = "litellm-admins"
  friendly_name = "LiteLLM admins"

  depends_on = [pocketid_group.immich_users]
}

# Confidential client: LiteLLM's generic SSO sends the client secret; PKCE stays off
# (not verified to be sent).
resource "pocketid_client" "litellm" {
  count = var.pocketid_oidc_enabled && var.litellm_enabled ? 1 : 0

  name         = "LiteLLM"
  client_id    = "litellm"
  is_public    = false
  pkce_enabled = false

  callback_urls       = ["${local.litellm_url}/sso/callback"]
  allowed_user_groups = [pocketid_group.litellm_admins[0].id]
}

# ADR-005 exception, same as Secret/forgejo-oidc: the provider returns the client
# secret only at create time, so Terraform seeds it.
resource "kubernetes_secret_v1" "litellm_oidc" {
  count = var.pocketid_oidc_enabled && var.litellm_enabled && var.argocd_enabled ? 1 : 0

  metadata {
    name      = "litellm-oidc"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }

  data = {
    client_id     = pocketid_client.litellm[0].id
    client_secret = pocketid_client.litellm[0].client_secret
  }
}

resource "pocketid_group" "hermes_users" {
  count = var.pocketid_oidc_enabled && var.hermes_agent_enabled ? 1 : 0

  name          = "hermes-users"
  friendly_name = "Hermes users"

  depends_on = [pocketid_group.immich_users]
}

# Public client (ADR-029): the dashboard does PKCE with no client secret, so
# there is no kubernetes_secret_v1 for Hermes OIDC.
resource "pocketid_client" "hermes" {
  count = var.pocketid_oidc_enabled && var.hermes_agent_enabled ? 1 : 0

  name         = "Hermes"
  client_id    = local.hermes_oidc_client_id
  is_public    = true
  pkce_enabled = true

  callback_urls       = ["${local.hermes_dashboard_url}/auth/callback"]
  allowed_user_groups = [pocketid_group.hermes_users[0].id]
}
