# ADR-004: Argo CD SSO via Dex + GitHub OAuth App

## Status

Accepted

2026-10-07: replacement is [ADR-012](ADR-012-argocd-pocket-id-oidc.md) (Proposed).
Terraform already removed Dex and the GitHub SSO variables; the cluster no longer
uses this login path. ADR-012 stays Proposed until a homelab passkey login via
Pocket ID is confirmed end-to-end.

## Date

2026-09-17

## Context

Argo CD UI previously used only the local `admin` password. Lab-wide SSO via
Pocket ID was considered, but that adds an IdP deploy and API reachability
chicken-egg to the first `terraform apply` (ADR-003 command 1).

Argo CD already bundles **Dex**, which can federate to GitHub. Operators want
GitHub login without standing up a separate IdP first.

Constraint: a GitHub **OAuth App** (client ID + secret) is required for Dex’s
GitHub connector. The official Terraform `integrations/github` provider cannot
create OAuth Apps, and GitHub does not expose a suitable create API for normal
IaC. Creating the OAuth App must stay a **manual prerequisite**.

## Decision

1. **Argo CD SSO = Dex + GitHub**, configured in Terraform
   ([`terraform/argocd.tf`](../../terraform/argocd.tf)) when
   `argocd_dex_github_enabled` is true.

2. **OAuth App is manual (one-time / per environment)**
   - Homepage: `https://argocd.<tailnet>.ts.net`
   - Callback: `https://argocd.<tailnet>.ts.net/api/dex/callback`
   - Store client ID/secret in SOPS-encrypted tfvars (never plaintext Git).
   - See [Creating the GitHub OAuth App](#creating-the-github-oauth-app) below.

3. **RBAC**
   - Grant `role:admin` only to GitHub usernames in `argocd_dex_github_admins`
     via `g, <username>, role:admin`.
   - Set `scopes` to `[groups, email, preferred_username]` so those entries
     match Dex claims (chart default `[groups]` alone does not — empty app
     list while logged in as GitHub user).
   - No `policy.default` — users who authorize but are not listed get no Argo
     permissions.
   - Optional `argocd_dex_github_org` restricts the Dex connector to that org.

4. **Local `admin` remains** break-glass (password from Terraform output).

5. **Pocket ID** is deferred for lab-wide IdP / other apps; not required for
   Argo CD SSO.

## Creating the GitHub OAuth App

GitHub OAuth Apps cannot be created via Terraform. Do this once per
environment (e.g. production tailnet) before enabling Dex in tfvars.

1. Open [GitHub → Settings → Developer settings → OAuth Apps](https://github.com/settings/developers)
   (or **Organization settings → Developer settings → OAuth Apps** if the app
   should be org-owned).
2. Click **New OAuth App**.
3. Fill in:
   - **Application name:** e.g. `Argo CD (homelab)`
   - **Homepage URL:** `https://argocd.<tailnet>.ts.net`  
     Example for this lab: `https://argocd.tailc64409.ts.net`
   - **Application description:** optional
   - **Authorization callback URL:**  
     `https://argocd.<tailnet>.ts.net/api/dex/callback`  
     Example: `https://argocd.tailc64409.ts.net/api/dex/callback`  
     The path must be exactly `/api/dex/callback` (Argo CD / Dex).
4. Click **Register application**.
5. Copy the **Client ID**.
6. Click **Generate a new client secret**, copy the secret immediately (shown once).
7. Put both into SOPS-encrypted tfvars (then decrypt before plan/apply):

   ```hcl
   argocd_dex_github_enabled       = true
   argocd_dex_github_client_id     = "Iv1...."   # or the Client ID string
   argocd_dex_github_client_secret = "...."
   argocd_dex_github_admins        = ["your-github-username"]
   # optional: argocd_dex_github_org = "your-org"
   ```

   ```bash
   sops terraform/terraform.enc.tfvars
   ./scripts/decrypt_secrets.sh
   terraform -chdir=terraform plan
   terraform -chdir=terraform apply
   ```

8. Ensure Argo UI is reachable (`argocd_ui_enabled = true`) so HTTPS callback
   works over Tailscale.

**Rotate:** Generate a new client secret in the GitHub OAuth App UI, update
tfvars, apply. Revoke the old secret on GitHub if it leaked.

**Do not** use a GitHub App here — Dex’s GitHub connector expects a classic
**OAuth App** (client ID + client secret).

## Authentication / OIDC notes

- Dex is the OIDC IdP toward Argo CD; GitHub is the upstream OAuth provider.
- Callback URL must be HTTPS (satisfied by Tailscale Ingress when
  `argocd_ui_enabled` is true).
- Client secret lands in Terraform state via Helm `configs.secret.extra`
  (same class of risk as other platform secrets).

## Consequences

- Bootstrap still two commands (ADR-003); SSO is part of command 1 once tfvars
  are set.
- Operators must create/rotate the GitHub OAuth App outside Terraform.
- Random GitHub users who complete OAuth cannot administer Argo CD unless
  listed in `argocd_dex_github_admins`.
