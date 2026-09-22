# ADR-007: Coder platform on Kubernetes (self-hosted workspaces)

## Status

Proposed

## Date

2026-09-20

## Context

The lab needs self-hosted **[Coder](https://coder.com)** workspaces (server +
ephemeral pods on Kubernetes).

GitOps / secrets / IdP order are already fixed: **ADR-002** (Argo +
`features.yaml`), **ADR-003** (TF = chicken-egg platform only), **ADR-005**
(`SopsSecret` for day-2 secrets), **ADR-006** (Pocket ID at wave **5**; OIDC
consumers at wave **≥ 10**; waves are convention, not a DAG — keep dependents
`enabled: "false"` until prerequisites are Healthy).

Coder facts (do not invent chart pins here):

- Official Helm chart `coder/coder` — **pin version in the implement PR**
- External Postgres for durable deploys; embedded SQLite = spike only
- UI can use OIDC; this lab uses **Pocket ID only** (no GitHub UI login)
- **External auth** (GitHub App / user OAuth) is separate from UI login and is
  what lets workspace agents `git clone` private repos
- Workspace templates / quotas / image pins are out of scope for first implement

This ADR decides delivery ownership, wave, Postgres preference, UI login,
private-repo auth, and feature-toggle defaults — not hostnames or chart pins.

## Decision

1. **Argo owns Coder server Helm** (`coder/coder`). Do **not** add a long-lived
   Terraform `helm_release` for Coder.
2. **`platform-coder` at wave `10`**, after Pocket ID (wave **5**) when OIDC is
   in scope. Keep `enabled: "false"` until the chosen phase’s prerequisites are
   met (do not rely on wave numbers alone).
3. **Postgres:** CNPG `Database` CR + managed role on shared `postgresql`
   (Atuin / Pocket ID pattern). SQLite allowed only as an explicit lab spike.
4. **UI login = Pocket ID OIDC only.** Prefer Terraform to provision the Pocket
   ID OIDC client (+ groups). Store client id/secret via TF Secret /
   `SopsSecret` (ADR-005) — never plaintext Helm values. HTTPS
   `CODER_ACCESS_URL` (exact key per chart values) required for callbacks.
   Password / built-in auth allowed as a documented Phase A spike only.
5. **Private clone = Coder external auth** (prefer GitHub App + user OAuth).
   Login ≠ clone credentials. Interim fine-grained PAT via `SopsSecret` only
   (TF may seed); never bake PATs into images or Helm values. Do **not**
   register a GitHub OAuth App for Coder UI login.
6. **TF exceptions (bootstrap/seed only — not day-2 Helm):**
   1. Pocket ID OIDC client + groups for Coder
   2. Interim fine-grained GitHub PAT seed (Secret / `SopsSecret`)
7. **Access:** Prefer Tailscale private ingress for admin UI first; wildcard
   workspace DNS/ingress is a later phase. Quotas before many concurrent
   workspaces; first template optional at wave **20+**.

### Deploy order

```text
wave -10  storage
wave -5   operators
wave 0    CNPG cluster
wave 5    Pocket ID (ADR-006)
wave 10   platform-coder
wave 20+  templates / optional
```

Enable path: IdP Healthy → OIDC client + secrets → HTTPS access URL → enable
Coder (OIDC). External auth (Phase F) can land after UI login works. Phased
spike: password-only server first is OK if documented; full auth is E → F.

```mermaid
flowchart TB
  wIdP["5 Pocket ID"] --> oidc[OIDC client + SopsSecret]
  oidc --> wCoder["10 platform-coder"]
  url[HTTPS CODER_ACCESS_URL] --> wCoder
  extAuth[GitHub App / external auth] --> tpl["20+ templates"]
  wCoder --> tpl
```

## Alternatives Considered

### Docker / VM outside Kubernetes

Breaks ADR-002 GitOps. **Rejected.**

### Embedded SQLite as default

Weaker than shared CNPG; diverges from Atuin / Pocket ID. **Rejected as
default**; spike OK with migrate-before-durable note.

### Skip OIDC initially

**Allowed as Phase A** with explicit deferral to Pocket ID (Phase E); still
wave ≥ 10.

### GitHub OAuth as Coder UI login (dual or GitHub-only)

Second OAuth client + account-linking; dilutes ADR-006 single-IdP posture;
confuses login with clone auth. **Rejected** (do not implement as Phase E2).
GitHub stays for external auth / private clone only. Revisit only via ADR
amendment.

### PAT baked into templates / Helm values

**Rejected.** Interim fine-grained PAT only via `SopsSecret` (+ TF seed OK).

### Rely on UI login alone for private clone

Login identity ≠ workspace git credentials. **Rejected** — external auth
required for private repos.

### Deploy Coder before Pocket ID / Terraform `helm_release` for Coder

**Rejected** when OIDC is required (wave ≥ 10 still if password-only). Coder
Helm stays Argo; TF only for the exceptions in Decision §6.

## Consequences

**Positive:** Same GitOps path as other day-2 apps; single UI IdP; clone auth
separate from login; CNPG for durable state; clear enable gate.

**Risks:** Wildcard workspace ingress complexity; workspace resource cost;
OIDC breaks if access URL ≠ redirect URIs; operators mistaking any GitHub
wiring for UI login; GitHub App private key / PAT are high-value secrets;
storage class readiness at implement time.

**Mitigations:** `enabled: "false"` until values + secrets + access URL ready;
CNPG over SQLite; Tailscale UI first; GitHub App + user external auth (interim
PAT in `SopsSecret` only); document no GitHub UI login in implement notes.

## Implementation notes

Docs-only. Follow-up PRs own Application path, values, Database CR, secrets,
ingress, OIDC client, external auth, and first template.

| Phase | Work                                                                                                     | Done when                          |
| ----- | -------------------------------------------------------------------------------------------------------- | ---------------------------------- |
| A     | Accept this ADR                                                                                          | Status → Accepted                  |
| B     | Argo path + values stub; `features.yaml` `platform-coder` wave **10**, `enabled: "false"`                | App exists, disabled               |
| C     | CNPG Database/role + DB/OIDC/external-auth secrets via `SopsSecret`                                      | Secrets + DB ready                 |
| D     | HTTPS access URL (Tailscale preferred) + enable server                                                   | UI reachable privately             |
| E     | Pocket ID OIDC (+ groups; prefer TF) wired; callbacks match                                              | Pocket ID login works              |
| F     | External auth (GitHub App + user OAuth; interim PAT TF-seed OK) + optional first template / quotas notes | Private `git clone` in a workspace |

Chart pin and exact `sourcePath` / `valuesPath` belong in the implement PR.
Agents: cite **ADR-007**; do not treat login as clone credentials; do not
enable GitHub OAuth as UI login.
