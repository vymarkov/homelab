# ADR-009: Coder private GitHub workspaces (external auth + Dev Container)

## Status

Accepted (amended 2026-09-28:
[ADR-010](ADR-010-coder-envbuilder-codespaces-ux.md) **target** supersedes
Decision §4–§5 — clone via envbuilder Git URL; Dev Container runtime is
envbuilder, not nested DinD + `coder_devcontainer`. Until ADR-010 is
**Accepted**, the published template may still be the nested interim.)

## Date

2026-09-27

## Context

[ADR-007](ADR-007-coder-platform-k8s.md) Phase F deferred private `git clone`.
[ADR-008](ADR-008-coder-templates-k8s.md) shipped template **kubernetes**
without GitHub link or repo clone. Goal: Codespaces-like private repo access
(`vymarkov/k8s-homelab`) — **auto-clone on start** + run the repo’s
`.devcontainer/`.

**License:** lab runs Coder **CE** → **one** external auth provider only
(Premium for more). Source: [Coder external auth](https://coder.com/docs/admin/external-auth).

**UI login unchanged:** Pocket ID only (`coder` / `coder-users`). GitHub is
clone credentials, not Coder UI login.

### Codespaces vs Coder

| Aspect | GitHub Codespaces | Coder (this lab) |
| --- | --- | --- |
| Entry | Repo-first: **Code → Codespaces** | Template-first; default `git_repo` auto-clones |
| Identity | GitHub = UI + git | Pocket ID = UI; GitHub App = git |
| Private clone | Automatic with repo access | Install App + Link GitHub once, then clone on start |
| Dev environment | Builds/runs `.devcontainer` | **[ADR-010](ADR-010-coder-envbuilder-codespaces-ux.md) (Proposed):** envbuilder single-layer attach (target); interim: sidecar DinD + DOOD `coder_devcontainer` |
| Host | GitHub VM + container | `coder-workspaces` / `local-path` |
| Multi-provider git | N/A | CE: one github.com provider |

ADR-008’s plain Ubuntu template does not apply `.devcontainer/` — A+B+C
(external auth + auto-clone + Dev Containers) are the done-when. Runtime for
C is owned by ADR-010.

## Decision

1. **GitHub App** for Coder **external auth** — not UI login. Create the App
   **manually** in GitHub (not Terraform); TF only stores client id/secret and
   wires env (same constraint as Argo CD OAuth Apps in ADR-004). See
   [Creating the GitHub App](#creating-the-github-app) below.
2. **One CE provider:** `CODER_EXTERNAL_AUTH_0_ID=primary-github`,
   `TYPE=github`. Client id/secret via **Terraform** (like `coder-oidc`):
   SOPS **tfvars** → `kubernetes_secret_v1` **`Secret/coder-github-external-auth`**
   (`client_id` / `client_secret`) → Helm `secretKeyRef` (`optional: true` until
   the Secret exists). Non-secret `ID` / `TYPE` / `APP_INSTALL_URL` are set on
   ConfigMap `coder-public` only when `coder_external_auth_enabled` (envFrom).
   **No** in-cluster `SopsSecret` — same ADR-005 bootstrap/seed exception as
   `Secret/coder-oidc` (Layer 3 / multi-cluster without Git-encrypted day-2
   Secret edits). Callback:
   `{CODER_ACCESS_URL}/external-auth/primary-github/callback`.
3. **App permissions:** Contents Read (Write if push); Metadata Read.
   Set `CODER_EXTERNAL_AUTH_0_APP_INSTALL_URL` (non-secret) on `coder-public`
   to `https://github.com/apps/<app-slug>/installations/new` so the Coder UI
   surfaces **Install GitHub App** before Link (users outside the owning
   account/org otherwise get a GitHub 404). No plaintext client secrets in Git.
4. **Auto-clone (wiring superseded by ADR-010):** `coder_external_auth` with
   `optional = false` **from first template publish that includes this
   module** (Link GitHub is required before workspace create — no
   soft-optional rollout). `git_repo` defaults to
   `https://github.com/vymarkov/k8s-homelab.git` (mutable; empty skips).
   Optional `git_branch` (empty = repo default). **Interim (nested template):**
   [`git-clone`](https://registry.coder.com/modules/coder/git-clone) to
   `~/k8s-homelab` (or folder from URL). **Target ([ADR-010](ADR-010-coder-envbuilder-codespaces-ux.md)):**
   envbuilder `ENVBUILDER_GIT_URL` / external-auth credentials into
   `/workspaces` — drop outer-agent `git-clone` when ADR-010 is Accepted.
5. **Dev Container (superseded by ADR-010):** **Interim:** privileged
   `docker:dind` **sidecar** + `devcontainers-cli` + **`coder_devcontainer`**
   on the clone path (`devcontainer_config` parameter; default
   `.devcontainer/devcontainer.json`). Repo `.devcontainer` uses
   **docker-outside-of-docker** against the sidecar sock (not nested
   `docker-in-docker`). That path auto-starts `.devcontainer` but Open
   attaches to the outer agent — not Codespaces UX. **Target runtime:
   [ADR-010](ADR-010-coder-envbuilder-codespaces-ux.md) (envbuilder).**
   Workspace pods remain **privileged** (sidecar today; in-image Docker after
   ADR-010) — see ADR-008 §7.

## Creating the GitHub App

GitHub Apps cannot be created via Terraform for this flow. Do this once per
environment before enabling external auth in tfvars. Upstream:
[Coder external auth — GitHub](https://coder.com/docs/admin/external-auth).

1. Open [GitHub → Settings → Developer settings → GitHub Apps](https://github.com/settings/apps)
   (or **Organization settings → Developer settings → GitHub Apps**).
2. Click **New GitHub App**.
3. Fill in:
   - **GitHub App name:** e.g. `Coder external auth (homelab)`
   - **Homepage URL:** `{CODER_ACCESS_URL}`  
     Example: `https://coder.tailc64409.ts.net`
   - **Callback URL:**  
     `{CODER_ACCESS_URL}/external-auth/primary-github/callback`  
     Example: `https://coder.tailc64409.ts.net/external-auth/primary-github/callback`  
     Path id must match `CODER_EXTERNAL_AUTH_0_ID` (`primary-github`).
   - **Webhook:** inactive / not required for clone-only external auth.
   - **Repository permissions:** Contents **Read** (or **Read and write** if
     workspaces push); Metadata **Read**.
4. Create the App. Copy **Client ID** and generate a **Client secret**.
5. **Install** the App on the account/org that owns `vymarkov/k8s-homelab`
   (and any other private repos operators need). If other humans will Link
   GitHub, make the App **public** (Advanced) so install works outside the
   owning account — otherwise they get a GitHub 404 on Link.
6. Note the **app slug** from the App URL (`github.com/apps/<slug>`) for
   `CODER_EXTERNAL_AUTH_0_APP_INSTALL_URL`.
7. Put credentials into SOPS-encrypted tfvars (names fixed in the implement PR;
   pattern mirrors OIDC):

   ```hcl
   coder_external_auth_enabled       = true
   coder_github_app_client_id        = "Iv...."
   coder_github_app_client_secret    = "...."
   coder_github_app_install_url      = "https://github.com/apps/<slug>/installations/new"
   ```

   ```bash
   sops terraform/terraform.enc.tfvars
   ./scripts/decrypt_secrets.sh
   terraform -chdir=terraform plan
   terraform -chdir=terraform apply
   ```

8. Ensure Coder UI is reachable over HTTPS (`CODER_ACCESS_URL`) so the
   callback works (same Tailscale ingress constraint as OIDC).

**Rotate:** New client secret in the GitHub App UI → update tfvars → apply.
Revoke the old secret on GitHub if it leaked.

**Install UX:** Operators (and each linking user, when the App is public) must
open **Install GitHub App** (Coder UI link from `APP_INSTALL_URL`, or GitHub
directly) **before** Link GitHub succeeds for private repos.

## Alternatives Considered

### GitHub OAuth App instead of GitHub App

- Pros: Simpler create flow; no per-user App install step.
- Cons: Weaker repo scoping; Coder docs prefer App for fine-grained perms and
  install URL UX.
- **Allowed fallback** only when a GitHub App is blocked (org policy, no App
  create rights). Prefer App for this lab.

### Fine-grained PAT as primary clone auth

- Pros: Quick spike; no OAuth dance.
- Cons: Manual rotation; not Codespaces-like; easy to bake into images.
- **Rejected** as primary. Break-glass only as TF-seeded Secret per ADR-007
  (SOPS tfvars → `kubernetes_secret_v1`; never Git `SopsSecret` / Helm values).

### GitHub as Coder UI login

- Pros: One identity for UI + git.
- Cons: Conflicts with Pocket ID IdP (ADR-006/007); CE still only one
  *external auth* provider — does not free a second git host.
- **Rejected.** UI stays Pocket ID (`coder` / `coder-users`).

### Empty default `git_repo` / clone-only ship (no Dev Container)

- Pros: Smaller first PR; less privileged surface.
- Cons: Misses the Codespaces goal (A+B without C).
- **Rejected.** Done-when is A+B+C together.

### In-cluster `SopsSecret` for App client credentials

- Pros: Matches day-2 ADR-005 path for app secrets.
- Cons: Same multi-cluster / Layer 3 friction as OIDC; ADR-007 already seeds
  `coder-oidc` via TF.
- **Rejected.** Use TF `Secret/coder-github-external-auth` under the ADR-005
  bootstrap/seed exception (not a Git-synced `SopsSecret`).

### Multi-provider external auth on CE

- Pros: GitHub + GitLab (etc.) in one deployment.
- Cons: CE allows **one** provider; more needs Premium.
- **Rejected** without an explicit Premium upgrade exception.

### Envbuilder as primary

- Pros: Single-layer attach (Codespaces-like); image-build path some Coder
  templates use.
- Cons: Extra moving part vs built-in Dev Containers CLI; envbuilder is
  maintenance-mode upstream.
- **Accepted via [ADR-010](ADR-010-coder-envbuilder-codespaces-ux.md)** —
  nested CLI cannot meet Codespaces attach UX.

## Consequences

**Positive:** Link GitHub → workspace ≈ clone + Dev Container; CE-legal; TF
secret rotation; install URL makes App install discoverable in the UI.

**Risks:** Install App + Link GitHub required before create. **Privileged
workspace pods** — larger blast radius than ADR-008’s plain agent (see
ADR-010 / ADR-008 §7); cluster PSA must allow privileged (Terraform labels
`coder-workspaces`). Interim Dev Container uses DOOD against the sidecar
sock. App secret in TF state / SOPS tfvars. CE cannot add a second git host
without Premium. Default `git_repo` is this lab’s URL (mutable parameter
covers forks/other repos). Nested sidecar + `coder_devcontainer` is interim;
see ADR-010.

### Authentication

| Concern | Mechanism |
| --- | --- |
| Coder UI | Pocket ID OIDC — ADR-007 (`Secret/coder-oidc` via TF) |
| Private GitHub clone | External auth `primary-github`; `Secret/coder-github-external-auth` via TF |

## Implementation notes

**Done when A+B pass** (C owned by ADR-010; D preferred in same change set):

| Step | Work | Done when |
| --- | --- | --- |
| A | GitHub App (runbook above); TF → `Secret/coder-github-external-auth` + Helm `CODER_EXTERNAL_AUTH_0_*` + `APP_INSTALL_URL` | Install + Link GitHub works |
| B | Template: `coder_external_auth` (`optional = false`) + default `git_repo` + clone on start | Auto-cloned `k8s-homelab` (interim: `~/…` via `git-clone`; target: `/workspaces` via ADR-010) |
| C | Dev Container runtime | **[ADR-010](ADR-010-coder-envbuilder-codespaces-ux.md)** — envbuilder single-layer UX (interim: DinD sidecar + DOOD `coder_devcontainer`) |
| D | [docs/coder-platform.md](../coder-platform.md) | Operators can follow A–C |

Amends ADR-007 Phase F (TF exception: `Secret/coder-github-external-auth`,
like `coder-oidc`). Privileged / envbuilder workspace shape:
[ADR-008](ADR-008-coder-templates-k8s.md) §7 and ADR-010.
