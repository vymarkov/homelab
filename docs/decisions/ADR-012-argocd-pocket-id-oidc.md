# ADR-012: Argo CD login via Pocket ID OpenID Connect

## Status

Proposed

## Date

2026-10-07

## Context

[ADR-004](ADR-004-argocd-dex-github-sso.md) sends Argo CD UI login through
bundled Dex to a GitHub OAuth app. That choice avoided a chicken-egg: the
first `terraform apply` installs Argo CD, and Pocket ID is an Argo CD
application that cannot exist yet. GitHub also cannot be created by
Terraform, so the OAuth app stayed a manual prerequisite.

[ADR-006](ADR-006-pocket-id-oidc-deploy-order.md) has since made Pocket ID
the lab IdP. Coder and Immich already get a dedicated group and confidential
client from `terraform/pocketid-oidc.tf` when `pocketid_oidc_enabled` is
true, after the IdP is Healthy. Pocket ID is passkey-only and is a real
OpenID Connect issuer (`{APP_URL}/.well-known/openid-configuration`). The
`groups` scope puts group **names** in the ID token `groups` claim
([scopes and claims](https://pocket-id.org/docs/guides/scopes-and-claims)).

Argo CD in this repo is Helm chart `argo-cd` `9.3.7`
([`terraform/argocd.tf`](../../terraform/argocd.tf)). Current Argo CD can
talk to an external OIDC issuer with `configs.cm["oidc.config"]` and PKCE
(`enablePKCEAuthentication`). The callback is
`{argocd url}/auth/callback`. Dex is the path for providers that are not
OIDC, or when more than one upstream login is required.

The operator chose a single login: Pocket ID. If Pocket ID is down, the
local `admin` password is the break-glass login. GitHub SSO is removed in
the same change. The GitHub token Argo CD uses to clone this repo
(`argocd_github_token`) is clone credentials, not UI login, and stays.

Edition: Argo CD OIDC and PKCE are in the OSS chart already pinned here.
Pocket ID is the existing lab IdP (image `v2.15.0`). No paid IdP feature.

## Decision

1. **Argo CD UI login is Pocket ID, directly.** Dex is off
   (`dex.enabled = false`) on every apply, including applies where SSO is
   still off. There is no `dex.config` and no GitHub connector.
2. **SSO turns on with the existing Layer 3 switch** `pocketid_oidc_enabled`
   (IdP Healthy, `STATIC_API_KEY` mounted). While that flag is false, the
   Helm release has no `oidc.config`. The UI offers the local `admin`
   password. That covers the first production apply and the local k3d
   cluster (`examples/complete/`). The local `admin` account stays enabled
   after SSO is turned on.
3. **Layer 3 client** in [`terraform/pocketid-oidc.tf`](../../terraform/pocketid-oidc.tf),
   same provider (`trozz/pocketid` `~> 2.4.2`) as Coder and Immich. Count
   is `pocketid_oidc_enabled && argocd_enabled`:

   | Piece | Value |
   | --- | --- |
   | Group | `argocd-admins` (`pocketid_group`, friendly name “Argo CD admins”) |
   | Client id | `argocd` |
   | Client | confidential (`is_public = false`), `pkce_enabled = true` |
   | Who may sign in | `allowed_user_groups` = that group only |
   | Login callbacks | `{local.argocd_url}/auth/callback`, `http://localhost:8085/auth/callback` |
   | Logout callbacks | `local.argocd_url` (`logout_callback_urls`) |

   `local.argocd_url` is already
   `https://argocd${ts_suffix}.{tailnet_network_name}.ts.net`
   (no trailing slash). The localhost callback is the Argo CD CLI
   (`argocd login --sso`), which listens on port 8085. Terraform creates
   the group empty. Membership is the Pocket ID UI, same as `coder-users`.

4. **Helm wiring** when the client exists:

   - `oidc.config` name `Pocket ID`, issuer `local.pocket_id_app_url`,
     `clientID` `argocd`, `clientSecret: $oidc.pocketid.clientSecret`,
     `enablePKCEAuthentication: true`.
   - `requestedScopes`: `openid`, `profile`, `email`, `groups`.
   - `requestedIDTokenClaims`: `groups` essential.
   - `refreshTokenThreshold`: `10m`. Pocket ID’s ID token lasts 1 hour and
     it issues refresh tokens without the `offline_access` scope. 10m
     refreshes near expiry and stays shorter than the token lifetime.
   - Logout URL:
     `{pocket_id_app_url}/api/oidc/end-session?id_token_hint={{token}}&post_logout_redirect_uri={{logoutRedirectURL}}`.
     Argo CD fills `{{token}}` and `{{logoutRedirectURL}}` (base URL; this
     install has no root path).
   - Client secret goes in Helm `configs.secret.extra` key
     `oidc.pocketid.clientSecret`. The provider returns the secret only at
     create; it lives in Terraform state. This is the same ADR-005
     exception as the Coder OIDC client: platform Terraform, not a Git
     `SopsSecret`. Argo CD reads the Helm secret key, so there is no
     separate `kubernetes_secret_v1`.

5. **RBAC** (`policy.csv`), always:

   ```text
   g, cursor-mcp, role:readonly
   g, argocd-admins, role:admin
   ```

   Leave `scopes` unset so the chart default `[groups]` matches the Pocket
   ID group **name** `argocd-admins`. Leave `policy.default` unset. The
   account name Argo CD shows is Pocket ID’s stable `sub`. Admin rights
   come from the group. `cursor-mcp` stays the API-key account from
   [docs/argocd-mcp-cursor.md](../argocd-mcp-cursor.md).

6. **Delete the GitHub SSO variables** and their pass-throughs:
   `argocd_dex_github_enabled`, `argocd_dex_github_client_id`,
   `argocd_dex_github_client_secret`, `argocd_dex_github_org`,
   `argocd_dex_github_admins` in `terraform/`, `examples/complete/`, and
   `examples/disaster-recovery/`. Delete the Dex GitHub precondition on
   `helm_release.argocd`.

7. **Issuer reachability** is the existing MagicDNS hairpin used by Coder
   ([docs/oidc-pocket-id.md](../oidc-pocket-id.md)). The issuer string is
   `local.pocket_id_app_url`. Do not point it at the Pocket ID ClusterIP.

8. **On acceptance, this ADR supersedes ADR-004.** Dex and GitHub SSO are
   already removed in code; acceptance waits on a confirmed homelab passkey
   login via Pocket ID, not on keeping ADR-004 as the live login path.

### Enable order

1. Pocket ID Healthy, `/setup` done, `TF_VAR_pocketid_api_token` set
   (ADR-006 / `docs/oidc-pocket-id.md`).
2. `pocketid_oidc_enabled = true` and apply. That apply creates the group,
   the client, and the Argo CD `oidc.config` together.
3. In Pocket ID, add the human admin to group `argocd-admins`.
4. Open the Argo CD URL, choose **Log in via Pocket ID**, approve the
   passkey. Confirm the session has `role:admin`.
5. Delete the GitHub OAuth app in GitHub after that login works. It is
   unused once Dex is gone.

### Verify

- `pocketid_oidc_enabled = false`: plan shows no Pocket ID client and no
  `oidc.config`; the Dex Deployment is absent; local `admin` login works.
- After the flag is on: `argocd-server` can GET
  `{pocket_id_app_url}/.well-known/openid-configuration` from inside the
  pod. A member of `argocd-admins` reaches the UI as admin. A user outside
  that group is stopped by Pocket ID (“not allowed to access this
  service”). Logout returns to the Argo CD URL and the next login asks for
  a passkey again. `argocd login --sso` completes against
  `http://localhost:8085/auth/callback`.
- If logout fails with an unregistered redirect, add the exact URL from
  that error to `logout_callback_urls` and apply again.
- If a member of `argocd-admins` gets a session with no Argo role, the
  `groups` claim did not arrive. Then set `enableUserInfoGroups: true`
  (Pocket ID userinfo is `{APP_URL}/api/oidc/userinfo` and returns the same
  `groups` claim). Do that only after a failed login shows the claim is
  missing.

## Alternatives Considered

### Keep Dex and point an OIDC connector at Pocket ID

- Pros: Callback stays `/api/dex/callback`; Dex can merge a second upstream later.
- Cons: Extra process. Pocket ID already puts `groups` in the ID token. The operator chose one issuer, so Dex’s multi-connector role is unused.
- Rejected: Argo CD talks to Pocket ID directly, and Dex is turned off.

### Create the Pocket ID client in the UI and store the secret in SOPS tfvars

- Pros: Matches the manual GitHub OAuth app flow.
- Cons: Pocket ID clients are already created by Terraform for Coder and Immich. A hand-made client splits ownership and fights `client_id = "argocd"` on the next Layer 3 apply.
- Rejected: Layer 3 owns the client.

### Keep GitHub SSO as a second login

- Pros: UI login still works when Pocket ID or CNPG is down, without the local admin password.
- Cons: Argo CD’s direct OIDC config has one issuer. Two logins means Dex stays. The operator chose to remove GitHub in the same change.
- Rejected: one Pocket ID login; local `admin` is the fallback.

## Consequences

- UI login depends on Pocket ID, CNPG, and MagicDNS hairpin. When those are down, use the local `admin` password (Terraform output, same as today).
- Passkey-only. A lost authenticator is a Pocket ID recovery problem; Argo CD cannot fall back to a GitHub password.
- Removing Dex ends existing GitHub UI sessions on the next Helm upgrade. Have the `admin` password available before that apply.
- The OIDC client secret is in Terraform state and in the Argo CD Helm secret, same class of risk as the current Dex GitHub client secret.
- Rotating the client secret means replacing `pocketid_client.argocd` (the provider does not return the secret again after create) and applying so Helm picks up the new value.
- People who are not in `argocd-admins` never get an Argo CD session through SSO. Adding or removing admins is a Pocket ID group edit, then a new login. Group changes apply on the next token refresh (Pocket ID checks group membership at refresh).
- Implement PR updates [AGENTS.md](../../AGENTS.md) (SSO section) and [docs/oidc-pocket-id.md](../oidc-pocket-id.md) (Argo CD client next to Coder and Immich), and marks ADR-004 superseded when this ADR is Accepted.
- Local k3d and any wrapper that leaves `pocketid_oidc_enabled` false keep password login. They do not need a reachable Pocket ID API for the Argo CD Helm release.
