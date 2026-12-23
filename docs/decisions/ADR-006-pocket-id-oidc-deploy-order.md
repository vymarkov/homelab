# ADR-006: Pocket ID as Argo CD IdP (CNPG PostgreSQL) and OIDC deploy order

## Status

Accepted (amended 2026-09-20: ApplicationSet wave semantics; identity wave 4/5)

## Date

2026-09-14

> **Note (ADR-055):** Pocket ID moved to v3.3.0 and the Terraform provider to
> `pocket-id/pocketid ~> 3.1`; the v2 401 race below does not exist on v3.
> See [ADR-055](ADR-055-pocket-id-v3-upgrade.md). This ADR's decision is
> otherwise unchanged.

## Context

`AGENTS.md` requires that ADRs for apps needing authentication **consider OIDC
up front** (via the lab’s Pocket ID instance), including callback/HTTPS
implications and TrueNAS catalog-vs-native gaps. Today that guidance has no
backing IdP ADR or runbook: there is no decided IdP Application path for
Pocket ID, and no mandatory deploy order relative to OIDC client apps.

GitOps shape is already fixed by **ADR-002**: Argo ApplicationSet +
`argocd/config/features.yaml` toggles (`enabled`, `autoSync`, `sourcePath`,
`namespace`, `wave`), with `argocd.argoproj.io/sync-wave` set from `wave`.
**ADR-003** splits bootstrap: Terraform owns chicken-egg platform (Argo CD,
Tailscale, sops-secrets-operator); Argo owns CNPG operator/cluster
and day-2 apps. Sync waves on **master** today:

| Wave | Role (current) |
| --- | --- |
| `-5` | operators — `platform-cnpg-operator` (Argo) |
| `0` | data plane — `platform-cnpg-cluster` / `platform-cnpg-cluster-helm` (Argo) |
| `4` | identity data — Pocket ID `Database` / role (convention) |
| `5` | identity IdP — `platform-pocket-id` (+ secrets); also other app DBs (e.g. Atuin) |
| `10` | apps — Atuin, Linkding, … |

Argo CD export/backup CronJob is **not** an ApplicationSet app; it is Terraform
platform (`argocd_backup_enabled`).

**Wave semantics (normative):** `features.yaml` `wave` is stamped on each
Application as `argocd.argoproj.io/sync-wave`, but ApplicationSet children
**autoSync independently**. Cross-Application waves are an **organizational
convention**, not an Argo-enforced DAG. Hard order is: keep dependents
`enabled: "false"` until prerequisites are Healthy, and use resource-level
sync-waves / `depends-on` **inside** a single Application when needed.

There is an identity Application path under `argocd/` (`platform-pocket-id*`);
keep it `enabled: "false"` until the enable checklist is met. Day-2 secrets for
OIDC client material belong under **ADR-005** (`SopsSecret` / SOPS Secrets
Operator), not plaintext Helm values.

Homelab ingress:

- **Private apps** — Tailscale Operator / Tailscale Serve
- **Some public apps** — Cloudflare Tunnel (e.g. Linkding)

OIDC clients almost always need **HTTPS callback / redirect URLs**; that
constrains which ingress path Pocket ID and each consumer use.

Pocket ID needs a database. The shared CNPG cluster is already Argo-owned
(`platform-cnpg-cluster-helm` at wave **0**). App databases follow the Atuin
pattern: managed role on the cluster + CNPG `Database` CR under `argocd/`
(e.g. `argocd/atuin/postgresql-database.yaml`). Deploying Pocket ID as a
Terraform Helm release would race that data plane and reintroduce dual
ownership of “platform that depends on Argo CRs.”

### Pocket ID (facts; do not invent chart pins)

[Pocket ID](https://pocket-id.org/docs/introduction) is a self-hosted
**OIDC/OAuth2** provider aimed at simple SSO. Relevant upstream properties:

- **Passkey-only** authentication (WebAuthn) — no password login path
- **HTTPS required** for a secure context (WebAuthn), except literal
  `localhost`
- OpenID discovery:
  `{APP_URL}/.well-known/openid-configuration`
- OIDC clients are created in the Pocket ID **admin UI** (or later via API /
  Terraform provider once an API token exists); first admin is created once
  via `/setup`
- Database: `DB_CONNECTION_STRING` — provider inferred from the DSN;
  `postgresql://` / `postgres://` selects PostgreSQL (default without that
  prefix is SQLite)
- Upstream packaging is **Docker-first**. There is **no official Helm chart**;
  community charts exist but upstream documents them as **unsupported**. A k8s
  deploy may use a community chart **or** bjw-s `app-template` / raw manifests —
  **the implement PR chooses**; this ADR does **not** pin a chart name or
  version

This ADR decides **IdP role, delivery ownership, database backend, and
mandatory deploy order** — not the concrete chart pin or ingress hostname.

## Decision

1. **Pocket ID is the lab IdP** for day-2 apps that support OIDC, unless a
   per-app ADR explicitly defers or rejects OIDC for that app.
2. **Delivery:** Pocket ID is an **Argo CD Application** toggled in
   `argocd/config/features.yaml` as `platform-pocket-id`. It is **not** a
   Terraform `helm_release`. Keep any TF dual-ownership reference entry
   `enabled: "false"` or omit it (ADR-003).
3. **Database: PostgreSQL on the shared CNPG cluster (required).** Do **not**
   use SQLite + PVC for lab Pocket ID.
   - Add a managed role (e.g. `pocketid`) + password `SopsSecret` on the
     cluster (same pattern as `postgresql-atuin-role`).
   - Add a CNPG `Database` CR (e.g. under `argocd/pocket-id/` or adjacent path)
     targeting cluster `postgresql`, owner matching that role — **Healthy
     before** enabling the Pocket ID workload Application.
   - Configure Pocket ID with
     `DB_CONNECTION_STRING=postgresql://…` (or `DB_CONNECTION_STRING_FILE`)
     pointing at the shared service (e.g. in-cluster DSN to
     `postgresql-rw.postgresql.svc` / pooler if used — **pin hostname in the
     implement PR**).
4. **Deploy order is mandatory** (extends ADR-002 / ADR-003 layers):

   ```text
   Layer 1  terraform apply — bootstrap platform (Argo CD, …)
   Layer 2  Argo ApplicationSet —
            CNPG operator (-5) → CNPG cluster (0) →
            Pocket ID Database/role → platform-pocket-id (identity wave)
            then OIDC consumer apps (≥ 10)
   Layer 3  (optional) Terraform that talks to a live Pocket ID API
            (trozz/pocketid on the public registry, ~> 2.4.2) using
            operator-supplied UUID as STATIC_API_KEY
            (TF_VAR_pocketid_api_token before plan) to create OIDC clients —
            requires Healthy IdP after /setup + Secret pocket-id-static-api
   ```

5. **Sync-wave scheme (convention):**

   ```text
   -5   operators (CNPG)
    0   data plane (CNPG cluster)
    4   identity data — Pocket ID Database/role Application(s)
    5   identity IdP — platform-pocket-id (+ secrets)
   10   apps (including OIDC clients: Linkding, Immich consumers, …)
   ```

   Keep Application annotation `argocd.argoproj.io/sync-wave` consistent with
   `features.yaml` `wave`. Apps that **require** OIDC at startup must use wave
   **≥ 10**, stay `enabled: "false"` until `platform-pocket-id` is Healthy, and
   may use **same-Application** resource `depends-on` / sync-waves — not
   Application→Application dependencies (unsupported by this ApplicationSet).
6. **Do not enable** `platform-pocket-id` until:
   - CNPG cluster is Healthy
   - Pocket ID `Database` CR + role secret exist and the database is ready
   - `ENCRYPTION_KEY` (and DB URI) are available via `SopsSecret` (or ADR-005
     temporary TF seed only until operator Healthy, then move to `SopsSecret`)
   - HTTPS `APP_URL` from Terraform ConfigMap `pocket-id-public` (MagicDNS via
     `env` + `tailnet_network_name`; Ingress also TF-owned)
7. **Do not enable** an OIDC-dependent consumer until all of:
   - `platform-pocket-id` is `enabled: "true"` and **Healthy**
   - HTTPS `APP_URL` for Pocket ID is reachable
   - An OIDC client exists (admin UI and/or Layer 3 Terraform)
   - Client id/secret live in an encrypted **`SopsSecret`** (ADR-005), never
     plaintext in Git Helm / TrueNAS values long-term
8. **Bootstrap chicken-egg:** first Pocket ID admin (`/setup`) is **manual
   once**. Terragrunt (or similar) may orchestrate TF roots and wait hooks but
   **cannot** remove `/setup` or invent an API token before an admin exists.
9. **TrueNAS catalog apps:** follow `AGENTS.md` — OIDC may only be available
   via **native** app config / admin UI / config file, not catalog
   `questions.yaml`. Document any catalog gap in the **per-app** ADR (Immich
   / ADR-001 style).
10. **Kubernetes packaging:** lab implement uses bjw-s **`app-template`**
    (chart `4.6.2`, image pinned in values). Community Helm remains an allowed
    alternative in other environments; this ADR is not a universal chart lock.
    Packaging **must** still wire PostgreSQL via `DB_CONNECTION_STRING`.
    DSN host pin: `postgresql-rw.postgresql.svc.cluster.local:5432`.
    **`APP_URL` + Tailscale Ingress** are Terraform (`terraform/pocket-id.tf`),
    gated on `argocd_enabled` — not hardcoded in Argo values.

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
  subgraph layer1 [Layer 1 Terraform]
    tf[terraform apply bootstrap]
  end
  subgraph layer2 [Layer 2 Argo]
    w5op["-5 CNPG operator"]
    w0["0 CNPG cluster"]
    wDb["4 pocket-id Database + role"]
    wId["5 platform-pocket-id"]
    wApps["10 OIDC consumer apps"]
  end
  tf --> w5op --> w0 --> wDb --> wId --> wApps
  pocket[Pocket ID Healthy + HTTPS APP_URL]
  setup["Manual /setup + API token"]
  client[OIDC client UI or Layer 3 TF]
  sops[SopsSecret client id/secret]
  wId --> pocket --> setup --> client --> sops --> wApps
```

## Alternatives Considered

### Keycloak / Authentik / Authelia as lab IdP

- Pros: Mature feature sets (IdP federation, policies, optional password +
  MFA paths)
- Cons: Heavier ops surface for this homelab; `AGENTS.md` already names Pocket
  ID as the lab OIDC example; passkey-only simplicity matches the desired UX
- Rejected for now: Pocket ID as default IdP; revisit only with an explicit ADR

### Deploy Pocket ID as Terraform Helm (`terraform/pocket-id.tf`)

- Pros: Single `terraform apply` with other platform charts; easier to feed
  secrets from tfvars on day 0
- Cons: Depends on Argo-owned CNPG Database/role readiness; dual ownership vs
  ADR-003; cannot create Immich OIDC clients in the same apply as first IdP
  bring-up anyway
- Rejected: IdP workload stays Argo; optional Layer 3 TF only after IdP is live

### SQLite + PVC for Pocket ID

- Pros: Fewer moving parts; no Database CR
- Cons: Weaker backup/HA story next to lab CNPG; diverges from Atuin/shared
  Postgres pattern; ADR-003 already invested in CNPG as data plane
- Rejected: PostgreSQL on shared CNPG is required

### Deploy Pocket ID at wave 10 alongside apps

- Pros: One less wave bucket
- Cons: Race — OIDC-required apps can sync and fail auth before the IdP is
  Healthy; violates mandatory order
- Rejected: identity stays at wave **5**; consumers at **≥ 10**

### Terragrunt `run-all` as a single command for all layers

- Pros: Ordered TF roots; familiar multi-stack UX
- Cons: Does not wait for Argo Healthy without custom hooks; cannot automate
  `/setup` / first API token; not used in this repo today
- Rejected as a requirement: optional operator glue later; not part of this ADR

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
- Aligns IdP storage with shared CNPG and the Atuin Database CR pattern
- Extends ADR-002 / ADR-003 without putting CNPG-dependent IdP in Terraform
- Aligns OIDC client secrets with ADR-005 (`SopsSecret`)
- Makes HTTPS / WebAuthn / callback requirements visible before implement PRs

### Negative / risks

- **Ordering failures** if someone enables `platform-pocket-id` before the
  Database CR/role is ready, or enables an OIDC consumer before the IdP is
  Healthy
- **HTTPS / WebAuthn constraints** on Pocket ID `APP_URL` and every consumer
  callback URL (ingress choice deferred to implement PR, but HTTPS is not
  optional for real use)
- **Passkey-only UX** — no password fallback; lost authenticators need a
  recovery story outside this ADR
- **No official Helm chart** — community chart or `app-template`/manifests
  choice carries support/ownership risk until proven
- **Layer 3** Immich/TrueNAS OIDC wiring still needs an apply after the IdP is
  Healthy (`pocketid_oidc_enabled`); client resources live in
  `terraform/pocketid-oidc.tf` (trozz/pocketid ~> 2.4.2 from the public
  registry — see `docs/oidc-pocket-id.md`). Provider auth and Secret `STATIC_API_KEY`
  use an operator-generated UUID (`TF_VAR_pocketid_api_token` / Secret
  `pocket-id-static-api`) — an intentional ADR-005 exception for this
  automation credential only (not a SopsSecret, not `random_password`).
  Immich’s own OAuth settings remain in the Immich admin UI / config file
  (TrueNAS catalog has no OIDC fields).

### Mitigations

- Keep `platform-pocket-id` `enabled: "false"` until CNPG DB + HTTPS + secrets
  + `/setup` path are ready; document issuer URL in `docs/oidc-pocket-id.md`
- Gate consumer enablement on the checklist in Decision §7 — **this** is the
  cross-app ordering mechanism (not Application sync-wave numbers alone)
- Prefer resource-level sync-waves / `depends-on` **inside** an Application
  (e.g. Secret before Deployment); do not assume ApplicationSet waits for
  another Application to become Healthy
- Implement documents packaging pins in values / features — ADR records
  lab choice (app-template + Tailscale `pocket-id`)
- Per-app ADRs still record TrueNAS catalog OIDC gaps and callback URL details

## Implementation notes

This ADR is **docs-only**. Follow-up PRs own the Application path, Database
CR, ingress, secrets, and first consumer.

Suggested phases:

| Phase | Work | Done when |
| --- | --- | --- |
| A | This ADR accepted | Status → Accepted |
| B | Pocket ID role + `SopsSecret` + CNPG `Database` CR in Git; `features.yaml` entry wave **4**; cluster role list updated | Database ready when enabled |
| C | Add `platform-pocket-id` path + `features.yaml` at wave **5**, `enabled: "false"`; packaging = bjw-s app-template; wire `DB_CONNECTION_STRING` to shared Postgres | Application exists but disabled |
| D | TF ConfigMap `APP_URL` + Tailscale Ingress (`terraform/pocket-id.tf`) + `ENCRYPTION_KEY` via `SopsSecret` | Pocket ID can start with secure context + Postgres |
| E | Enable Pocket ID; complete `/setup`; document issuer URL + discovery in `docs/oidc-pocket-id.md` | IdP Healthy; runbook merged |
| F | First consumer (e.g. Linkding or Immich) — OIDC client + `SopsSecret` + wave **≥ 10** / Layer 3 TF as applicable | Consumer Healthy with Pocket ID OIDC |
| G | Confirm `AGENTS.md` cites **ADR-006**, identity convention waves **4/5**, Argo delivery, and **CNPG PostgreSQL** | Agents follow this ADR |

Feature toggle name expected: `platform-pocket-id` (exact path under `argocd/`
left to the implement PR). Schema of `features.yaml` stays the same; content
grows.

OIDC / deploy-order / Postgres section **is** this whole ADR — callback URL
HTTPS and PostgreSQL requirements must not be deferred only to PR text.
