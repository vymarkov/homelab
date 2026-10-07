# Argo CD Pocket ID OpenID Connect Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make Argo CD log in through Pocket ID OpenID Connect and remove Dex plus the GitHub OAuth app.

**Architecture:** Pocket ID stays the lab IdP (ADR-006). When `pocketid_oidc_enabled` and `argocd_enabled` are both true, `terraform/pocketid-oidc.tf` creates group `argocd-admins` and confidential client `argocd`. The same apply writes that client into the Argo CD Helm release as `oidc.config` and turns Dex off. While the flag is false, the Helm release has no `oidc.config` and the local `admin` password is the only UI login. The GitHub clone token (`argocd_github_token`) is unchanged.

**Tech Stack:** Terraform 1.15.0 (devbox), Helm chart `argo-cd` `9.3.7`, provider `trozz/pocketid` `~> 2.4.2`, Pocket ID `v2.15.0`.

## Global Constraints

- Spec: `docs/decisions/ADR-012-argocd-pocket-id-oidc.md`. Copy values from there; do not invent a second client id, group name, or callback path.
- Group name `argocd-admins`, friendly name `Argo CD admins`. Client id `argocd`. `is_public = false`. `pkce_enabled = true`. `allowed_user_groups` is that group only.
- Login callbacks: `${local.argocd_url}/auth/callback` and `http://localhost:8085/auth/callback`. Logout callback: `local.argocd_url` (`logout_callback_urls`).
- Resource count: `var.pocketid_oidc_enabled && var.argocd_enabled ? 1 : 0`.
- Issuer string is `local.pocket_id_app_url`. Do not point it at the Pocket ID ClusterIP.
- `dex.enabled = false` on every apply. No `dex.config`. No GitHub connector.
- Helm secret key is exactly `oidc.pocketid.clientSecret`, referenced from `oidc.config` as `$oidc.pocketid.clientSecret`. No separate `kubernetes_secret_v1` and no Git `SopsSecret` for this client.
- `requestedScopes`: `openid`, `profile`, `email`, `groups`. `requestedIDTokenClaims`: `groups` essential. `refreshTokenThreshold`: `10m`. `enablePKCEAuthentication: true`.
- Logout URL: `{pocket_id_app_url}/api/oidc/end-session?id_token_hint={{token}}&post_logout_redirect_uri={{logoutRedirectURL}}`.
- `policy.csv` is always these two lines, including when SSO is off: `g, cursor-mcp, role:readonly` and `g, argocd-admins, role:admin`. Leave `scopes` unset. Leave `policy.default` unset.
- Delete `argocd_dex_github_enabled`, `argocd_dex_github_client_id`, `argocd_dex_github_client_secret`, `argocd_dex_github_org`, `argocd_dex_github_admins` from `terraform/`, `terraform-dev/`, and `terraform-dr/`.
- Keep `argocd_github_token` and the local `admin` account.
- Run Terraform inside devbox (`devbox run --` when `DEVBOX_SHELL_ENABLED` is unset).
- Do not commit `terraform/terraform.tfvars`, `terraform-dev/terraform.tfvars`, `.env`, or kubeconfigs. Do not print client secrets in the PR, the plan, or command output.
- This repo has no unit-test runner. Each task’s check is the command in that task, with the expected exit or output written there.

## File map

| File | Responsibility |
| --- | --- |
| `terraform/pocketid-oidc.tf` | Pocket ID group and OIDC client |
| `terraform/argocd.tf` | Helm `oidc.config`, Dex off, RBAC lines |
| `terraform/variables.tf` | Delete the five Dex GitHub variables |
| `terraform-dev/variables.tf`, `terraform-dev/main.tf` | Stop passing those variables |
| `terraform-dr/variables.tf`, `terraform-dr/main.tf` | Same pass-through removal |
| `terraform-dev/step1.tfvars`, `terraform-dev/terraform.tfvars.example` | Drop the Dex flag from committed dev tfvars |
| `terraform/terraform.enc.tfvars` | Drop the Dex keys from the committed SOPS file (values stay encrypted; never commit the decrypted file) |
| `AGENTS.md`, `docs/oidc-pocket-id.md` | Operator instructions |
| `docs/decisions/ADR-012-argocd-pocket-id-oidc.md`, `docs/decisions/ADR-004-argocd-dex-github-sso.md` | Status flip only after a successful passkey login |
| `docs/superpowers/plans/2026-10-07-local-k3d-dev-cluster-bootstrap.md` | Remove `-var=argocd_dex_github_enabled=false`, which errors once the variable is gone |

---

### Task 1: Pocket ID group and client

**Files:**
- Modify: `terraform/pocketid-oidc.tf` (append after the Coder outputs)

**Interfaces:**
- Consumes: `var.pocketid_oidc_enabled`, `var.argocd_enabled`, `local.argocd_url` (already defined in `terraform/argocd.tf`)
- Produces: `pocketid_group.argocd_admins[0].id`, `pocketid_client.argocd[0].client_secret` (sensitive, set only at create). Task 2 reads the secret. Do not add a Terraform output.

- [ ] **Step 1: Confirm the client is absent**

```bash
rg -n 'resource "pocketid_group" "argocd_admins"' terraform/pocketid-oidc.tf
```

Expected: exit code `1` and no output.

- [ ] **Step 2: Append the group and client**

Add this at the end of `terraform/pocketid-oidc.tf`:

```hcl
resource "pocketid_group" "argocd_admins" {
  count = var.pocketid_oidc_enabled && var.argocd_enabled ? 1 : 0

  name          = "argocd-admins"
  friendly_name = "Argo CD admins"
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
```

- [ ] **Step 3: Format and validate the module**

```bash
devbox run -- terraform -chdir=terraform fmt
devbox run -- terraform -chdir=terraform init -backend=false
devbox run -- terraform -chdir=terraform validate
```

Expected: `validate` prints `Success! The configuration is valid.`

- [ ] **Step 4: Confirm the resource exists**

```bash
rg -n 'resource "pocketid_client" "argocd"' terraform/pocketid-oidc.tf
```

Expected: exit code `0` and one match.

- [ ] **Step 5: Commit**

```bash
git add terraform/pocketid-oidc.tf
git commit -m "$(cat <<'EOF'
feat(argocd): add Pocket ID group and OIDC client

EOF
)"
```

---

### Task 2: Point the Helm release at Pocket ID and delete GitHub SSO

**Files:**
- Modify: `terraform/argocd.tf`
- Modify: `terraform/variables.tf` (delete the five `argocd_dex_github_*` variables, currently after `argocd_github_repo_url`)
- Modify: `terraform-dev/variables.tf` (delete the same five variables)
- Modify: `terraform-dev/main.tf` (delete the five module arguments)
- Modify: `terraform-dr/variables.tf` (delete the same five variables)
- Modify: `terraform-dr/main.tf` (delete the five module arguments)
- Modify: `terraform-dev/step1.tfvars` (delete `argocd_dex_github_enabled = true`)
- Modify: `terraform-dev/terraform.tfvars.example` (replace the ADR-004 Dex block)
- Modify: `terraform/terraform.enc.tfvars` via `sops` (delete keys only)

**Interfaces:**
- Consumes: `pocketid_client.argocd[0].client_secret` from Task 1, `local.pocket_id_app_url` from `terraform/pocket-id.tf`
- Produces: Helm values key `oidc.config` and secret key `oidc.pocketid.clientSecret` when `local.argocd_oidc_config != ""`. Dex Deployment disabled on every apply.

The Helm release already has `count = var.argocd_enabled`. Reference `pocketid_client.argocd[0]` only inside the true branch of a conditional whose condition is the same boolean that sets `local.argocd_oidc_config`. Terraform skips that branch when the string is empty, so a plan with `pocketid_oidc_enabled = false` does not index a missing client.

Do not add `depends_on` from this Helm release to the Pocket ID workload. The provider calls the Pocket ID API, which must already be Healthy before `pocketid_oidc_enabled` is turned on (ADR-012 enable order).

- [ ] **Step 1: Confirm the Dex variables are still declared**

```bash
rg -n 'variable "argocd_dex_github_enabled"' terraform/variables.tf terraform-dev/variables.tf terraform-dr/variables.tf
```

Expected: exit code `0` and three matches.

- [ ] **Step 2: Replace the Argo CD locals and Helm SSO block**

In `terraform/argocd.tf`, replace the entire top `locals` block (it only holds `argocd_url`, the Dex config, and the RBAC join) with:

```hcl
locals {
  argocd_url = "https://argocd${local.ts_suffix}.${var.tailnet_network_name}.ts.net"

  # Direct Pocket ID OIDC (ADR-012). Empty unless Layer 3 is on.
  argocd_oidc_config = var.pocketid_oidc_enabled && var.argocd_enabled ? trimspace(<<-EOT
    name: Pocket ID
    issuer: ${local.pocket_id_app_url}
    clientID: argocd
    clientSecret: $oidc.pocketid.clientSecret
    enablePKCEAuthentication: true
    requestedScopes: ["openid", "profile", "email", "groups"]
    requestedIDTokenClaims: {"groups": {"essential": true}}
    refreshTokenThreshold: 10m
    logoutURL: "${local.pocket_id_app_url}/api/oidc/end-session?id_token_hint={{token}}&post_logout_redirect_uri={{logoutRedirectURL}}"
  EOT
  ) : ""

  # cursor-mcp: dedicated apiKey account (docs/argocd-mcp-cursor.md).
  # argocd-admins is the Pocket ID group name (ADR-012).
  argocd_rbac_policy_csv = join("\n", [
    "g, cursor-mcp, role:readonly",
    "g, argocd-admins, role:admin",
  ])
}
```

In the Helm `values` list, set Dex off:

```hcl
    dex = {
      enabled = false
    }
```

Replace the `configs.secret` merge so the GitHub extra secret is gone and the Pocket ID secret is present only when `local.argocd_oidc_config` is non-empty:

```hcl
      secret = merge(
        {
          argocdServerAdminPassword = sensitive(terraform_data.argocd_admin_password_hash[0].output)
        },
        local.argocd_oidc_config != "" ? {
          extra = {
            "oidc.pocketid.clientSecret" = pocketid_client.argocd[0].client_secret
          }
        } : {}
      )
```

Replace the `configs.cm` merge so `dex.config` is gone:

```hcl
      cm = merge(
        {
          url                   = local.argocd_url
          "accounts.cursor-mcp" = "apiKey"
        },
        local.argocd_oidc_config != "" ? {
          "oidc.config" = local.argocd_oidc_config
        } : {}
      )
```

Replace the `configs.rbac` merge so it is only the policy file (no `scopes` key):

```hcl
      rbac = {
        "policy.csv" = local.argocd_rbac_policy_csv
      }
```

Delete the entire `lifecycle { precondition { ... } }` block on `helm_release.argocd` (the one whose error string cites ADR-004).

- [ ] **Step 3: Delete the five variables and their pass-throughs**

Delete these variable blocks from `terraform/variables.tf`, `terraform-dev/variables.tf`, and `terraform-dr/variables.tf` (the descriptions match today):

```hcl
variable "argocd_dex_github_enabled" {
  description = "Enable Argo CD SSO via bundled Dex + GitHub OAuth App (ADR-004)"
  type        = bool
  default     = false
}

variable "argocd_dex_github_client_id" {
  description = "GitHub OAuth App client ID for Argo CD Dex (manual OAuth App prereq)"
  type        = string
  sensitive   = true
  default     = ""
}

variable "argocd_dex_github_client_secret" {
  description = "GitHub OAuth App client secret for Argo CD Dex. Stored in state."
  type        = string
  sensitive   = true
  default     = ""
}

variable "argocd_dex_github_org" {
  description = "Optional GitHub org name for Dex connector filter; empty = no org filter"
  type        = string
  default     = ""
}

variable "argocd_dex_github_admins" {
  description = "GitHub usernames granted Argo CD role:admin via Dex SSO"
  type        = list(string)
  default     = []
}
```

Delete these five lines from both `terraform-dev/main.tf` and `terraform-dr/main.tf`:

```hcl
  argocd_dex_github_enabled       = var.argocd_dex_github_enabled
  argocd_dex_github_client_id     = var.argocd_dex_github_client_id
  argocd_dex_github_client_secret = var.argocd_dex_github_client_secret
  argocd_dex_github_org           = var.argocd_dex_github_org
  argocd_dex_github_admins        = var.argocd_dex_github_admins
```

In `terraform-dev/step1.tfvars`, delete the line `argocd_dex_github_enabled     = true`.

In `terraform-dev/terraform.tfvars.example`, replace the ADR-004 comment block (the `argocd_dex_github_enabled = false` line and the four commented assignments under it) with:

```hcl
# Argo CD UI login is Pocket ID when pocketid_oidc_enabled = true (ADR-012).
# Leave that flag false until the IdP is Healthy.
```

- [ ] **Step 4: Remove the Dex keys from the production SOPS tfvars**

`terraform/terraform.enc.tfvars` currently contains `argocd_dex_github_enabled`, `argocd_dex_github_client_id`, `argocd_dex_github_client_secret`, and `argocd_dex_github_admins`. `terraform-dr/terraform.enc.tfvars` does not.

```bash
sops terraform/terraform.enc.tfvars
```

Delete every line whose key is one of those four names, and delete a commented `argocd_dex_github_org` line if it is there. Save so sops writes the encrypted file again. Do not copy the secret values into the shell history, the commit message, or this plan.

If gitignored `terraform/terraform.tfvars` or `terraform-dev/terraform.tfvars` exist, delete the same keys there too. Do not `git add` those files.

Confirm the committed encrypted file no longer has the keys (this prints a count, not the values):

```bash
devbox run -- sops -d terraform/terraform.enc.tfvars | awk -F'=' '/^argocd_dex_github/ {c++} END {print c+0}'
```

Expected: `0`

- [ ] **Step 5: Format and validate all three roots**

```bash
devbox run -- terraform -chdir=terraform fmt
devbox run -- terraform -chdir=terraform-dev fmt
devbox run -- terraform -chdir=terraform-dr fmt
devbox run -- terraform -chdir=terraform init -backend=false
devbox run -- terraform -chdir=terraform validate
devbox run -- terraform -chdir=terraform-dev init -backend=false
devbox run -- terraform -chdir=terraform-dev validate
devbox run -- terraform -chdir=terraform-dr init -backend=false
devbox run -- terraform -chdir=terraform-dr validate
```

Expected: each `validate` prints `Success! The configuration is valid.`

- [ ] **Step 6: Confirm the Dex variables are gone from Terraform**

```bash
rg -n 'argocd_dex_github_' -g '*.tf' -g '*.tfvars' -g '*.example'
```

Expected: exit code `1` and no output. Historical mentions inside `docs/decisions/ADR-004-argocd-dex-github-sso.md` and `docs/decisions/ADR-012-argocd-pocket-id-oidc.md` are fine; this command does not scan markdown.

- [ ] **Step 7: Commit**

```bash
git add terraform/argocd.tf terraform/variables.tf terraform/terraform.enc.tfvars \
  terraform-dev/variables.tf terraform-dev/main.tf terraform-dev/step1.tfvars \
  terraform-dev/terraform.tfvars.example \
  terraform-dr/variables.tf terraform-dr/main.tf
git commit -m "$(cat <<'EOF'
feat(argocd): log in with Pocket ID and drop Dex GitHub SSO

EOF
)"
```

`git status` must not list `terraform/terraform.tfvars` or `terraform-dev/terraform.tfvars`. If either is staged, unstage it and do not commit it.

---

### Task 3: Document the new login path

**Files:**
- Modify: `AGENTS.md` (section `### Argo CD SSO (Dex + GitHub)`)
- Modify: `docs/oidc-pocket-id.md`
- Modify: `docs/superpowers/plans/2026-10-07-local-k3d-dev-cluster-bootstrap.md`

**Interfaces:**
- Consumes: group `argocd-admins`, client id `argocd`, callback `{local.argocd_url}/auth/callback` from Tasks 1–2
- Produces: operator text that matches the code. ADR status stays Proposed until Task 4.

- [ ] **Step 1: Replace the AGENTS.md SSO section**

Replace the heading and body of `### Argo CD SSO (Dex + GitHub)` with:

```markdown
### Argo CD SSO (Pocket ID)

See [ADR-012](docs/decisions/ADR-012-argocd-pocket-id-oidc.md). Argo CD talks
to Pocket ID directly (`oidc.config`). Dex is off. Group `argocd-admins` and
client `argocd` are created when `pocketid_oidc_enabled` is true after the
IdP is Healthy. Callback is `https://argocd.<tailnet>.ts.net/auth/callback`.
Add the human user to `argocd-admins` in the Pocket ID UI. Local `admin`
remains break-glass. `argocd_github_token` only clones the repo.
```

- [ ] **Step 2: Update `docs/oidc-pocket-id.md`**

In the packaging table, change the OIDC clients row to:

```markdown
| OIDC clients (Immich, Coder, Argo CD) via trozz/pocketid | `terraform/pocketid-oidc.tf` (when `pocketid_oidc_enabled`) |
```

After the numbered **Coder** paragraph in “Layer 3”, add:

```markdown
6. **Argo CD:** with `argocd_enabled=true`, the same apply creates group
   **argocd-admins** and client **argocd** (PKCE, confidential). The client
   secret is written into the Argo CD Helm release as
   `oidc.pocketid.clientSecret` (no output to paste, no Git SopsSecret).
   Add the human user to **argocd-admins**. Login callback is
   `{argocd URL}/auth/callback` (`local.argocd_url` in Terraform). CLI
   callback is `http://localhost:8085/auth/callback`. Issuer is
   `pocket_id_app_url`. Logout returns to the Argo CD URL.
```

In the import note, extend the client id list so it reads `immich` / `coder` / `argocd`.

- [ ] **Step 3: Stop the k3d bootstrap plan from setting a deleted variable**

In `docs/superpowers/plans/2026-10-07-local-k3d-dev-cluster-bootstrap.md`:

Delete every line whose text is `  -var="argocd_dex_github_enabled=false"` (seven occurrences: the step 1 plan, the step 1 apply, and the later plan/apply commands).

Replace the Global Constraints bullet that starts with `` `argocd_dex_github_enabled = true` requires `` with:

```markdown
- Argo CD UI login is Pocket ID only when `pocketid_oidc_enabled = true`
  (ADR-012). `step1.tfvars` leaves that flag `false`, so step 1 has no
  `oidc.config` and Dex is off. Sign in with the local `admin` password
  until a later apply turns the flag on against a Healthy Pocket ID.
```

Replace the step 1 plan step’s title `Plan step 1, with the Dex GitHub SSO flag forced off` with `Plan step 1`. Replace the paragraph under that command (the one that explains the `-var` override and the GitHub OAuth App) with:

```markdown
Expected: exits `0` and ends with a plan summary (`Plan: N to add, 0 to
change, 0 to destroy`). `pocketid_oidc_enabled` stays `false` in
`step1.tfvars`, so this plan does not call the Pocket ID API and does not
set `oidc.config`.
```

In that file’s Self-Review, delete the sentence about the `argocd_dex_github_enabled` precondition, and delete the sentence that says the `-var="argocd_dex_github_enabled=false"` override is used identically across tasks. Leave the `pocketid_api_token` length note in place.

- [ ] **Step 4: Confirm operator docs no longer tell people to create the GitHub OAuth app for Argo CD**

```bash
rg -n 'argocd_dex_github_enabled' AGENTS.md docs/oidc-pocket-id.md docs/superpowers/plans/2026-10-07-local-k3d-dev-cluster-bootstrap.md
```

Expected: exit code `1` and no output.

- [ ] **Step 5: Commit**

```bash
git add AGENTS.md docs/oidc-pocket-id.md \
  docs/superpowers/plans/2026-10-07-local-k3d-dev-cluster-bootstrap.md
git commit -m "$(cat <<'EOF'
docs: describe Argo CD login via Pocket ID

EOF
)"
```

---

### Task 4: Verify login on the live cluster, then accept the ADR

**Files:**
- Modify only after the checks below succeed: `docs/decisions/ADR-012-argocd-pocket-id-oidc.md`, `docs/decisions/ADR-004-argocd-dex-github-sso.md`

**Interfaces:**
- Consumes: the Helm release and Pocket ID client from Tasks 1–2
- Produces: ADR-012 status `Accepted` and ADR-004 status `Superseded by ADR-012`

This task applies Terraform to the homelab cluster that already runs Pocket ID. It does not apply `terraform/` at the local k3d cluster. If this session has no kubecontext for that cluster, or Pocket ID is not Healthy, stop after Step 1 and leave ADR-012 **Proposed**. Do not mark it Accepted on an untested login.

- [ ] **Step 1: Plan with SSO still off, then with it on**

From a devbox shell whose kubecontext is the homelab cluster (not k3d), and with `TF_VAR_pocketid_api_token` set:

```bash
devbox run -- terraform -chdir=terraform plan
```

Before flipping the flag, the plan must show `dex.enabled` going to false and must not show `pocketid_client.argocd` being created. Read the local `admin` password from the existing Terraform output and keep it available: this apply ends GitHub UI sessions.

Then set `pocketid_oidc_enabled = true` in the decrypted tfvars (gitignored) and plan again:

```bash
devbox run -- terraform -chdir=terraform plan
```

Expected plan includes `pocketid_group.argocd_admins`, `pocketid_client.argocd`, and an update to `helm_release.argocd` that sets `oidc.config`. It does not create a `kubernetes_secret` for the Argo CD client. Apply only after that review:

```bash
devbox run -- terraform -chdir=terraform apply
```

- [ ] **Step 2: Check discovery from the Argo CD server pod**

```bash
devbox run -- kubectl -n argocd exec deploy/argocd-server -- wget -qO- https://pocket-id.<tailnet>.ts.net/.well-known/openid-configuration
```

Use the real `pocket_id_app_url` (Terraform output or ConfigMap `pocket-id-public`). Expected: JSON that includes `"issuer"` equal to that URL and `"authorization_endpoint"` ending in `/authorize`. A TLS or DNS failure here means the MagicDNS hairpin Coder already uses is broken; fix that before calling login done. Do not change the issuer to the ClusterIP.

```bash
devbox run -- kubectl -n argocd get deploy argocd-dex-server
```

Expected: `Error from server (NotFound)`.

- [ ] **Step 3: Passkey login**

In the Pocket ID UI, add your user to group `argocd-admins`.

Open `https://argocd.<tailnet>.ts.net`, choose **Log in via Pocket ID**, approve the passkey. Expected: the UI loads and the user can administer applications (`role:admin`). The account name shown is Pocket ID’s `sub`.

Log out. Expected: the browser hits Pocket ID `/api/oidc/end-session` and lands back on the Argo CD URL. The next login asks for a passkey again.

If logout says the redirect URI is not registered, add the exact URL from that error to `logout_callback_urls` on `pocketid_client.argocd`, apply, and repeat logout.

If a member of `argocd-admins` gets a session with no Argo role, the `groups` claim was missing. Only then add `enableUserInfoGroups: true` to `local.argocd_oidc_config` (userinfo is `{APP_URL}/api/oidc/userinfo`) and apply again.

A Pocket ID user who is not in `argocd-admins` must be stopped by Pocket ID with “not allowed to access this service”.

Optional CLI check, from a machine that can open a browser:

```bash
argocd login argocd.<tailnet>.ts.net --sso --grpc-web
```

Expected: the callback is `http://localhost:8085/auth/callback` and the login succeeds for a member of `argocd-admins`.

- [ ] **Step 4: Accept ADR-012 and supersede ADR-004**

Do this step only after Step 3 succeeded.

In `docs/decisions/ADR-012-argocd-pocket-id-oidc.md`, replace the status section with:

```markdown
## Status

Accepted
```

In `docs/decisions/ADR-004-argocd-dex-github-sso.md`, replace the status section with:

```markdown
## Status

Superseded by [ADR-012](ADR-012-argocd-pocket-id-oidc.md)
```

Leave the rest of ADR-004 in place.

After the new login works, delete the GitHub OAuth app in GitHub’s developer settings. That click is outside the repo.

- [ ] **Step 5: Commit the status change**

```bash
git add docs/decisions/ADR-012-argocd-pocket-id-oidc.md docs/decisions/ADR-004-argocd-dex-github-sso.md
git commit -m "$(cat <<'EOF'
docs: accept Argo CD Pocket ID login

EOF
)"
```

If Step 3 did not run, do not create this commit.
