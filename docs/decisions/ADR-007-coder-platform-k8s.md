# ADR-007: Coder platform on Kubernetes (self-hosted workspaces)

## Status

Accepted (amended 2026-09-26: templates → ADR-008; 2026-09-27: external auth → ADR-009;
2026-09-29: Dev Container GHCR prebuild → ADR-011)

## Date

2026-09-20

## Context

The lab needs self-hosted **[Coder](https://coder.com)** workspaces (server +
ephemeral pods on Kubernetes).

GitOps / secrets / IdP order: **ADR-002** / **ADR-003** / **ADR-005** /
**ADR-006**.

Coder facts (do not invent chart pins here):

- Official Helm chart `coder` from `https://helm.coder.com/v2` — pin in
  `features.yaml` / implement PR (not invent pins in this ADR)
- Workspace templates / disk / `coder-workspaces` namespace: **ADR-008**
  (was out of scope for first server ship; quotas / image pins / wildcard
  DNS remain later)

This ADR decides delivery ownership, wave, Postgres preference, UI login,
private-repo auth, and feature-toggle defaults — not hostnames or chart pins.

## Decision

1. **Argo owns Coder server Helm** (`helm.coder.com/v2` chart `coder`). Do
   **not** add a long-lived Terraform `helm_release` for Coder.
2. **`platform-coder` at wave `10`**, after Pocket ID (wave **5**) when OIDC is
   in scope. Keep `enabled: "false"` until the chosen phase’s prerequisites are
   met (do not rely on wave numbers alone).
3. **Postgres:** CNPG `Database` CR + managed role on shared `postgresql`
   (Atuin / Pocket ID pattern). SQLite allowed only as an explicit lab spike.
4. **UI login = Pocket ID OIDC only.** Terraform provisions a dedicated Pocket
   ID group **`coder-users`** and OIDC client **`coder`** (callback
   `{CODER_ACCESS_URL}/api/v2/users/oidc/callback`). Client id/secret are
   seeded as cluster `Secret/coder-oidc` by the same Terraform root (Layer 3
   TF seed — not a Git `SopsSecret`; multi-cluster applies materialize the
   Secret locally). Never plaintext Helm values. HTTPS `CODER_ACCESS_URL`
   required for callbacks. Password / built-in auth allowed as a documented
   spike only.
5. **Private clone = Coder external auth** — detail in
   **[ADR-009](ADR-009-coder-github-external-auth.md)** (GitHub App;
   `Secret/coder-github-external-auth` via TF; CE: one provider; auto-clone +
   Dev Container). Login ≠ clone credentials. Interim fine-grained PAT only as
   TF-seeded Secret break-glass (SOPS tfvars → `kubernetes_secret_v1`; **not** a
   Git `SopsSecret`); never bake PATs into images or Helm values. Do **not**
   register GitHub OAuth for Coder UI login.
6. **TF exceptions (bootstrap/seed only — not day-2 Helm):**
   1. Namespace + Tailscale Ingress + `coder-public` ConfigMap
   2. Pocket ID OIDC client + **coder-users** group + `kubernetes_secret_v1.coder_oidc`
   3. `Secret/coder-github-external-auth` (ADR-009) and optional interim PAT
      seed — both TF `kubernetes_secret_v1` from SOPS tfvars only
   4. **`coder-workspaces` namespace + `coder/coderd` template publish** —
      see [ADR-008](ADR-008-coder-templates-k8s.md) (DinD/Dev Container
      template changes also under ADR-009)
   5. Optional `Secret/coder-devcontainer-ghcr` (GHCR PAT for private
      Dev Container image pull) —
      [ADR-011](ADR-011-coder-devcontainer-ghcr-prebuild.md)
7. **Access:** Prefer Tailscale private ingress for admin UI first; wildcard
   workspace DNS/ingress is a later phase. Quotas before many concurrent
   workspaces. First template ownership, disk policy, and
   `coder-workspaces` namespace: **ADR-008** (wave **20+** convention).

### Deploy order

After ADR-006 waves. Enable when IdP is Healthy, OIDC client + TF-seeded
`Secret/coder-oidc` and HTTPS access URL exist, then flip `platform-coder`
on. Password-only spike OK if documented; full auth is E → F (external auth
after UI login).

```mermaid
flowchart TB
  wIdP["5 Pocket ID"] --> oidc["OIDC client + TF Secret coder-oidc"]
  oidc --> wCoder["10 platform-coder"]
  url[HTTPS CODER_ACCESS_URL] --> wCoder
  extAuth[GitHub App / external auth] --> tpl["20+ templates ADR-008"]
  wCoder --> tpl
```

## Alternatives Considered

### Docker / VM outside Kubernetes

Breaks ADR-002 GitOps. **Rejected.**

### Embedded SQLite as default

Weaker than shared CNPG; diverges from Atuin / Pocket ID. **Rejected as
default**; spike OK with migrate-before-durable note.

### Skip OIDC initially

**Allowed as a documented spike** with explicit deferral to Pocket ID
(Phase E); still wave ≥ 10.

### GitHub UI login / PAT in Helm / login-as-clone

GitHub OAuth as Coder UI login, baking PATs into templates or Helm values, or
relying on UI login alone for private `git clone` — **Rejected.** See
Decision §5. Revisit GitHub UI login only via ADR amendment (do not implement
as Phase E2).

### Deploy Coder as Terraform `helm_release` (or before Pocket ID when OIDC required)

**Rejected.** Coder Helm stays Argo; TF only for Decision §6. Wave ≥ 10 still
applies for a password-only spike.

## Consequences

**Positive:** Same GitOps path as other day-2 apps; single UI IdP; clone auth
separate from login; CNPG for durable state; clear enable gate; OIDC client
secret not committed to Git (TF-seeded per cluster).

**Risks:** Wildcard workspace ingress complexity; workspace resource cost;
OIDC breaks if access URL ≠ redirect URIs; operators mistaking any GitHub
wiring for UI login; GitHub App private key / PAT are high-value secrets;
storage class readiness at implement time; users omitted from **coder-users**
cannot log in via the restricted client.

### Authentication / OIDC

| Item | Value |
| --- | --- |
| Group | `coder-users` |
| Client id | `coder` |
| Callback | `{CODER_ACCESS_URL}/api/v2/users/oidc/callback` |
| Cluster Secret | `coder-oidc` (`client_id` / `client_secret`) via TF |

## Implementation notes

Follow-up PRs own Application path, values, Database CR, secrets, ingress,
OIDC client, and external auth. First template / `coder-workspaces` /
disk policy: **ADR-008**.

| Phase | Work                                                                                                     | Done when                          |
| ----- | -------------------------------------------------------------------------------------------------------- | ---------------------------------- |
| B     | Argo path + values stub; `features.yaml` `platform-coder` wave **10**, `enabled: "false"`                | App exists, disabled               |
| C     | CNPG Database/role + DB URL via `SopsSecret`; OIDC Secret via TF Layer 3                                 | Secrets + DB ready                 |
| D     | HTTPS access URL (Tailscale preferred) + enable server                                                   | UI reachable privately             |
| E     | Pocket ID OIDC (`coder` / `coder-users`) wired; callbacks match; humans in group                         | Pocket ID login works              |
| F     | External auth + auto-clone + nested Dev Container → **[ADR-009](ADR-009-coder-github-external-auth.md)**; templates → **ADR-008**; Dev Container GHCR prebuild / `cacheFrom` → **[ADR-011](ADR-011-coder-devcontainer-ghcr-prebuild.md)** | Private repo workspace with clone + Dev Container; faster default-branch image pull |

Chart pin and exact `sourcePath` / `valuesPath` belong in the implement PR.
