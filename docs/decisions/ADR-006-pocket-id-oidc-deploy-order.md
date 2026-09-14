# ADR-006: Pocket ID as lab IdP and OIDC deploy order

## Status

Proposed

## Date

2026-09-14

## Context

`AGENTS.md` requires that ADRs for apps needing authentication **consider OIDC
up front** (via the lab’s Pocket ID instance), including callback/HTTPS
implications and TrueNAS catalog-vs-native gaps. Today that guidance has no
backing IdP ADR or runbook: there is no decided IdP, no Application path for
Pocket ID, and no mandatory deploy order relative to OIDC client apps.

GitOps shape is already fixed by **ADR-002**: Argo ApplicationSet +
`argocd/config/features.yaml` toggles (`enabled`, `autoSync`, `sourcePath`,
`namespace`, `wave`), with `argocd.argoproj.io/sync-wave` set from `wave`.
Sync waves on **master** today:

| Wave | Role (current) |
| --- | --- |
| `-10` | storage — `platform-longhorn` |
| `-5` | operators — `platform-cnpg-operator` |
| `0` | data plane — `platform-cnpg-cluster` (CNPG Cluster/CRs) |
| `10` | apps — Atuin, Linkding, Plex, Transmission, … |
| `20` | backup / optional — `app-argocd-backup` |

There is **no identity wave** yet. Day-2 secrets for OIDC client material belong
under **ADR-005** (`SopsSecret` / SOPS Secrets Operator), not plaintext Helm
values.

Homelab ingress:

- **Private apps** — Tailscale Operator / Tailscale Serve
- **Some public apps** — Cloudflare Tunnel (e.g. Linkding)

OIDC clients almost always need **HTTPS callback / redirect URLs**; that
constrains which ingress path Pocket ID and each consumer use.

### Pocket ID (facts; do not invent chart pins)

[Pocket ID](https://pocket-id.org/docs/introduction) is a self-hosted
**OIDC/OAuth2** provider aimed at simple SSO. Relevant upstream properties:

- **Passkey-only** authentication (WebAuthn) — no password login path
- **HTTPS required** for a secure context (WebAuthn), except literal
  `localhost`
- OpenID discovery:
  `{APP_URL}/.well-known/openid-configuration`
- OIDC clients are created in the Pocket ID **admin UI**; first admin is created
  once via `/setup`
- Upstream packaging is **Docker-first**. There is **no official Helm chart**;
  community charts exist but upstream documents them as **unsupported**. A k8s
  deploy may use a community chart **or** bjw-s `app-template` / raw manifests —
  **the implement PR chooses**; this ADR does **not** pin a chart name or
  version

This ADR decides **IdP role + mandatory deploy order**, not the concrete Helm
values or chart pin.

## Decision

1. **Pocket ID is the lab IdP** for day-2 apps that support OIDC, unless a
   per-app ADR explicitly defers or rejects OIDC for that app.
2. **Deploy order is mandatory:** the Pocket ID Application must be
   **Healthy** before any Application that **requires** Pocket ID OIDC for
   auth is enabled/synced with OIDC turned on.
3. **Sync-wave scheme (extends ADR-002):**

   ```text
   -10  storage (Longhorn)
   -5   operators (CNPG, sops-secrets-operator when present)
    0   data plane (CNPG cluster/CRs)
    5   identity — platform-pocket-id (NEW)
   10   apps (including OIDC clients: Linkding, future Mattermost, etc.)
   20   backup / optional jobs
   ```

   Apps that **require** OIDC at startup must use wave **≥ 10** and document
   `depends-on` / sync-wave relative to `platform-pocket-id` (wave **5**).
   Prefer also keeping Argo annotation `argocd.argoproj.io/sync-wave` consistent
   with `features.yaml` `wave` (ApplicationSet already maps `wave` → annotation).
4. **Do not enable** an OIDC-dependent app in `features.yaml` until all of:
   - `platform-pocket-id` is `enabled: "true"` and **Healthy**
   - HTTPS `APP_URL` for Pocket ID is reachable (Tailscale Serve / Cloudflare
     Tunnel / other ingress — **pick in the implement PR**)
   - An OIDC client exists in Pocket ID admin UI for that app
   - Client id/secret live in an encrypted **`SopsSecret`** (ADR-005), never
     plaintext in Git Helm values long-term
5. **Secrets:** OIDC client secrets and Pocket ID `ENCRYPTION_KEY` (and any
   similar bootstrap secrets) via `SopsSecret` / bootstrap per ADR-005; never
   inline in Helm values long-term. If `sops-secrets-operator` is not Healthy
   yet, first bring-up may use the **ADR-005 temporary TF seed**, then move to
   `SopsSecret` (same as other day-2 secrets).
6. **Bootstrap chicken-egg:** first Pocket ID admin (`/setup`) is **manual
   once**. Terraform may seed `ENCRYPTION_KEY` if needed for first bring-up
   under the ADR-005 temporary-seed exception; the age private key for SOPS
   remains a separate permanent bootstrap (ADR-005).
7. **TrueNAS catalog apps:** follow `AGENTS.md` — OIDC may only be available
   via **native** app config / admin UI / config file, not catalog
   `questions.yaml`. Document any catalog gap in the **per-app** ADR (Immich
   / ADR-001 style), not by assuming TrueNAS values expose OIDC.
8. **Kubernetes packaging (non-binding):** implement PR selects **community
   Helm chart** (unsupported by upstream) **or** bjw-s **`app-template`** /
   raw manifests. Do **not** treat this ADR as a chart/version lock.

### Authentication / OIDC (normative for consumers)

- Issuer / discovery base: Pocket ID `APP_URL` (HTTPS except local-only
  experiments on literal `localhost`)
- Discovery document: `{APP_URL}/.well-known/openid-configuration`
- **Callback / redirect URLs must be HTTPS** for real deployments (secure
  context + typical OIDC client requirements). Configure redirect URIs in
  Pocket ID to match the consumer’s public or Tailscale HTTPS URL exactly.
- Passkey-only UX: every human login path through Pocket ID expects WebAuthn;
  plan device enrollment and recovery accordingly.

```mermaid
flowchart TB
  subgraph waves [Argo sync waves]
    w10["-10 Longhorn"]
    w5["-5 operators"]
    w0["0 CNPG CRs"]
    wId["5 platform-pocket-id"]
    wApps["10 OIDC client apps"]
    w20["20 backup"]
  end
  w10 --> w5 --> w0 --> wId --> wApps --> w20
  pocket[Pocket ID Healthy + HTTPS APP_URL]
  client[OIDC client in admin UI]
  sops[SopsSecret client id/secret]
  wId --> pocket --> client --> sops --> wApps
```

## Alternatives Considered

### Keycloak / Authentik / Authelia as lab IdP

- Pros: Mature feature sets (IdP federation, policies, optional password +
  MFA paths)
- Cons: Heavier ops surface for this homelab; `AGENTS.md` already names Pocket
  ID as the lab OIDC example; passkey-only simplicity matches the desired UX
- Rejected for now: Pocket ID as default IdP; revisit only with an explicit ADR

### Deploy Pocket ID at wave 10 alongside apps

- Pros: One less wave bucket
- Cons: Race — OIDC-required apps can sync and fail auth before the IdP is
  Healthy; violates mandatory order
- Rejected: identity stays at wave **5**; consumers at **≥ 10**

### External SaaS IdP (Auth0, Google, etc.)

- Pros: No self-host; less chicken-egg
- Cons: Conflicts with private homelab SSO goal; Tailscale-private apps should
  not depend on external IdP availability for day-2 login
- Rejected for the default lab IdP

### Per-app local auth only (no shared IdP)

- Pros: Simplest per-app bootstrap; no deploy-order coupling
- Cons: Password sprawl; contradicts `AGENTS.md` OIDC-first ADR guidance
- Rejected as the **default**; a per-app ADR may still **defer** OIDC with an
  explicit note

## Consequences

### Positive

- Single, documented lab IdP and a wave/depends-on rule agents can follow
- Extends ADR-002 waves without changing ApplicationSet schema
- Aligns OIDC client secrets with ADR-005 (`SopsSecret`)
- Makes HTTPS / WebAuthn / callback requirements visible before implement PRs

### Negative / risks

- **Ordering failures** if someone flips an OIDC-required app `enabled: "true"`
  before `platform-pocket-id` is Healthy
- **HTTPS / WebAuthn constraints** on Pocket ID `APP_URL` and every consumer
  callback URL (Tailscale Serve vs Cloudflare Tunnel choice deferred to
  implement PR, but HTTPS is not optional for real use)
- **Passkey-only UX** — no password fallback; lost authenticators need a
  recovery story outside this ADR
- **Dual path** while some apps remain Terraform-managed without OIDC
- **No official Helm chart** — community chart or `app-template`/manifests
  choice carries support/ownership risk until proven

### Mitigations

- Keep `platform-pocket-id` at wave **5**, `enabled: "false"` until HTTPS +
  secrets + `/setup` are ready; document issuer URL in a short runbook
- Gate consumer enablement on the checklist in Decision §4
- Prefer Argo `depends-on` in addition to waves for apps that hard-require OIDC
  at startup
- Implement PR documents chosen packaging (community chart vs app-template /
  manifests) and pins versions there — not in this ADR
- Per-app ADRs still record TrueNAS catalog OIDC gaps and callback URL details

## Implementation notes

This ADR is **docs-only**. Follow-up PRs own the Application path, ingress,
secrets, and first consumer.

**Data dependency (do not assume the IdP has no storage):** Pocket ID needs
persistent state. Implement PR chooses **SQLite + PVC** or a **CNPG `Database`
CR** (wave **0** data plane before identity wave **5**). Either way, plan
storage/operator readiness before enabling `platform-pocket-id`.

Suggested phases:

| Phase | Work | Done when |
| --- | --- | --- |
| A | This ADR accepted | Status → Accepted |
| B | Add `platform-pocket-id` path + `features.yaml` entry at wave **5**, `enabled: "false"` until ready; packaging = community chart **or** bjw-s app-template / raw manifests (implement PR picks; no invented versions here); pick SQLite+PVC vs CNPG Database CR | Application exists but disabled |
| C | HTTPS ingress for `APP_URL` + `ENCRYPTION_KEY` via `SopsSecret` (or ADR-005 temporary TF seed if operator not Healthy yet, then move to `SopsSecret`) | Pocket ID can start with secure context |
| D | Enable Pocket ID; complete `/setup`; document issuer URL + discovery in short runbook `docs/oidc-pocket-id.md` | IdP Healthy; runbook merged |
| E | First consumer (pick one app with OIDC, e.g. Linkding) — client in admin UI + `SopsSecret` + wave **≥ 10** | Consumer Healthy with Pocket ID OIDC |
| F | Update `AGENTS.md` to cite **ADR-006** *and* identity wave **5** (IdP choice + deploy order — not only “consider OIDC”) | Agents cite ADR-006 and wave 5 |

Feature toggle name expected: `platform-pocket-id` (exact path under `argocd/`
left to the implement PR). Schema of `features.yaml` stays the same; content
grows.

OIDC / deploy-order section **is** this whole ADR — callback URL HTTPS
requirements are explicit above and must not be deferred only to PR text.
