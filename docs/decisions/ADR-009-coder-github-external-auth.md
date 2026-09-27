# ADR-009: Coder private GitHub workspaces (external auth + Dev Container)

## Status

Accepted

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
| Private clone | Automatic with repo access | Link GitHub once, then `git-clone` on start |
| Dev environment | Builds/runs `.devcontainer` | DinD + `coder_devcontainer` (not bare `example-base`) |
| Host | GitHub VM + container | `coder-workspaces` / `local-path` |
| Multi-provider git | N/A | CE: one github.com provider |

ADR-008’s plain Ubuntu template does not apply `.devcontainer/` — A+B+C
(external auth + auto-clone + Dev Containers) are the done-when.

## Decision

1. **GitHub App** for Coder **external auth** — not UI login. Create the App
   **manually** in GitHub (not Terraform); TF only stores client id/secret and
   wires env (same constraint as Argo CD OAuth Apps in ADR-004).
2. **One CE provider:** `CODER_EXTERNAL_AUTH_0_ID=primary-github`,
   `TYPE=github`. Client id/secret via **Terraform** (like `coder-oidc`):
   SOPS **tfvars** → `kubernetes_secret_v1` → Helm `secretKeyRef`. **No**
   in-cluster `SopsSecret`. Callback:
   `{CODER_ACCESS_URL}/external-auth/primary-github/callback`.
3. **App permissions:** Contents Read (Write if push); Metadata Read;
   `CODER_EXTERNAL_AUTH_0_APP_INSTALL_URL` from TF/Helm env (no plaintext
   secrets in Git).
4. **Auto-clone:** `coder_external_auth` (`optional = false` once live) +
   [`git-clone`](https://registry.coder.com/modules/coder/git-clone).
   `git_repo` defaults to `https://github.com/vymarkov/k8s-homelab.git`
   (mutable; empty skips). Clone to `~/k8s-homelab` (or folder from URL).
5. **Dev Container:** DinD workspace + `devcontainers-cli` +
   **`coder_devcontainer`** with `workspace_folder` = clone path (prefer
   this over agent discovery/autostart). Prefer built-in Dev Containers CLI
   over envbuilder. Match `.devcontainer/devcontainer.json` (incl. DinD).
   Expect **privileged** (or equivalent) workspace pods for DinD — amend
   [ADR-008](ADR-008-coder-templates-k8s.md) in the implement PR.
## Alternatives Considered

### GitHub OAuth App instead of GitHub App

OK if App is impractical; prefer App.

### Fine-grained PAT / GitHub UI login / empty default `git_repo` / clone-only
ship / in-cluster `SopsSecret` / multi-provider on CE

**Rejected** (PAT break-glass = TF seed only per ADR-007; UI = Pocket ID;
default URL = homelab; A+B+C required; TF secrets like `coder-oidc`; CE = one
provider).

### Envbuilder as primary

**Defer** unless built-in Dev Containers CLI cannot run this repo’s spec.

## Consequences

**Positive:** Link GitHub → workspace ≈ clone + Dev Container; CE-legal; TF
secret rotation.

**Risks:** Link GitHub required before create. **DinD needs privileged (or
equivalent) workspace pods** — larger blast radius than ADR-008’s plain agent;
nested DinD vs this repo’s `docker-in-docker` feature may need template
tweaks; cluster PSA must allow it. App secret in TF state / SOPS tfvars.
CE cannot add a second git host without Premium.

### Authentication

| Concern | Mechanism |
| --- | --- |
| Coder UI | Pocket ID OIDC — ADR-007 (`Secret/coder-oidc` via TF) |
| Private GitHub clone | External auth `primary-github`; TF `kubernetes_secret_v1` |

## Implementation notes

**Done when A+B+C pass** (D preferred in same change set):

| Step | Work | Done when |
| --- | --- | --- |
| A | GitHub App; TF vars + `kubernetes_secret_v1` + Helm `CODER_EXTERNAL_AUTH_0_*` | Link GitHub works |
| B | Template: external auth + default `git_repo` + `git-clone` | Auto-cloned `k8s-homelab` under home |
| C | Template: DinD + `coder_devcontainer` on clone path | `.devcontainer` builds/starts |
| D | [docs/coder-platform.md](../coder-platform.md) | Operators can follow A–C |

Amends ADR-007 Phase F (TF exception: GitHub App client Secret, like
`coder-oidc`). **Must amend ADR-008** in the same implement PR when the
**kubernetes** template gains DinD/privileged / Dev Container (disk, RBAC, or
namespace assumptions).
