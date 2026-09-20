# ADR-007: Coder platform on Kubernetes (self-hosted workspaces)

## Status

Proposed

## Date

2026-09-20

## Context

The lab needs self-hosted **cloud development environments / workspaces** so
agents and humans can work in disposable, reproducible pods instead of only on
laptops or ad-hoc VMs. This ADR is about **[Coder](https://coder.com)** (the
product: Coder server + workspace pods on Kubernetes) — **not** the teammate /
Cursor agent also nicknamed "Coder".

GitOps shape is already fixed by **ADR-002**: Argo ApplicationSet +
`argocd/config/features.yaml` toggles (`enabled`, `autoSync`, `sourcePath` /
Helm fields, `namespace`, `wave`), with `argocd.argoproj.io/sync-wave` stamped
from `wave`. **ADR-003** keeps Terraform to chicken-egg platform; Argo owns
day-2 apps. **ADR-005** requires day-2 secrets via encrypted `SopsSecret` (TF
seed only until the SOPS Secrets Operator is Healthy). **ADR-006** makes Pocket
ID the lab IdP at identity wave **5**, with OIDC consumers at wave **≥ 10**.

Sync-wave convention on master (organizational; ApplicationSet children still
autoSync independently — keep dependents `enabled: "false"` until prerequisites
are Healthy):

| Wave | Role |
| --- | --- |
| `-10` | storage (Longhorn historically TF-owned) |
| `-5` | operators (e.g. CNPG) |
| `0` | data plane — shared CNPG cluster (`postgresql` namespace) |
| `4` / `5` | Pocket ID Database / IdP (ADR-006) |
| `10` | apps / OIDC clients |
| `20+` | optional later layers (templates, extras) |

**Storage:** Longhorn has been the lab PVC backend historically; status may
vary by cluster. Coder needs durable volumes for **server Postgres** (if not
on shared CNPG) and typically for **workspace home / volume mounts** — call
out PVC / storageClass requirements in the implement PR; do not assume a
specific Longhorn version here.

**Access:** Admin UI should prefer **Tailscale private ingress** (MagicDNS),
matching Pocket ID / Argo CD patterns. Workspace access is a separate concern:
port-forward for spikes, Tailscale, and/or **wildcard DNS + ingress** for
`*.coder.<domain>`-style URLs — complexity called out under Consequences.

Coder supports OIDC; HTTPS **`CODER_ACCESS_URL` / APP_URL**-style public URL is
required for real OIDC callbacks. Secrets (DB password, OIDC client secret,
Postgres URI) belong in **SopsSecret**, not plaintext Helm values.

### Coder (facts; do not invent chart pins)

[Coder](https://coder.com) runs a control plane (Coder server) that provisions
**ephemeral workspace pods** (and related resources) on Kubernetes via
templates. Relevant properties for this lab:

- Official packaging includes a **Helm chart** (`coder/coder` on the official
  chart repo — **verify chart name/repo and pin version in the implement PR**;
  this ADR does **not** pin a chart version)
- Production-like deployments use an external **PostgreSQL**; embedded SQLite
  is acceptable only for short lab spikes
- OIDC/SSO is first-class; callback / redirect URLs need a stable **HTTPS**
  access URL
- Workspaces are **ephemeral pods** — resource quotas, default templates, and
  image pins are **out of scope** for the first implement PR beyond noting them

This ADR decides **delivery ownership, sync wave, Postgres preference, OIDC
order, and feature-toggle defaults** — not concrete chart versions, hostnames,
or the first workspace template.

## Decision

1. **Deploy Coder server on the homelab Kubernetes cluster via Argo CD.**
   Prefer the **official Coder Helm chart** (`coder/coder`). Confirm chart
   repo/name and **pin the chart version in the implement PR** — do not invent
   pins in this ADR.
2. **Sync wave:** `platform-coder` at wave **10** (acceptable range **8–10**
   if needed for local ordering). It must land **AFTER Pocket ID (wave 5)**
   when OIDC is enabled, and must **not** be enabled before the IdP is Healthy
   if OIDC is required at startup. If Phase A uses password-only auth, still
   keep the Application at wave **≥ 10** after platform operators / data plane.
3. **Postgres:** Prefer a **CNPG `Database` CR + managed role** on the shared
   `postgresql` namespace cluster (wave **0** data plane; Database/role likely
   wave **4–5** style, matching Atuin / Pocket ID) over embedded SQLite for
   the default path. Document SQLite as a **lab-spike-only** alternative
   (see Alternatives).
4. **OIDC:** Use **Pocket ID** as IdP (**ADR-006**). Store OIDC client id/secret
   in encrypted **`SopsSecret`** (ADR-005). Configure HTTPS
   **`CODER_ACCESS_URL` / APP_URL** (exact env/key names per chart values in
   the implement PR) before enabling OIDC — callbacks will fail on plain HTTP
   outside localhost experiments.
5. **`features.yaml`:** Add `platform-coder` (or `app-coder` if naming prefers
   app-* for non-IdP workloads — prefer **`platform-coder`** for the server)
   with `enabled: "false"` until values + secrets + access URL are ready.
6. **Workspaces** are ephemeral pods. Note **resource quotas** and defer
   **default templates** / image policy to later phases (out of scope for the
   first ADR implement beyond stubs).
7. **Terraform:** Do **not** add Coder as a long-lived `helm_release` in
   Terraform. Argo owns day-2 (ADR-002 / ADR-003). Optional TF ownership of
   Tailscale Ingress / public URL ConfigMap (Pocket ID pattern) is allowed in
   a later PR if MagicDNS should stay env-derived — not required by this ADR.

### Authentication / OIDC (normative)

- **IdP:** Pocket ID (`platform-pocket-id`, ADR-006) when OIDC is enabled.
- **Order:** IdP Healthy (wave **5**) → create OIDC client in Pocket ID → put
  client credentials in `SopsSecret` → enable Coder (wave **10**) with OIDC
  wired.
- **HTTPS access URL** required for real OIDC (redirect / callback URIs must
  match exactly what is registered in Pocket ID).
- **Phase A deferral:** Password auth (or Coder’s built-in first-user path)
  is allowed as an explicit **Phase A** spike with OIDC deferred to Phase E;
  document the deferral in implement PR notes and keep the wave ≥ 10.
- **Secrets:** Never commit plaintext OIDC client secrets or DB passwords in
  Helm values; use ADR-005 `SopsSecret` (TF seed only until operator Healthy).

### Deploy order (normative)

```text
wave -10  storage
wave -5   operators
wave 0    CNPG cluster
wave 5    Pocket ID (ADR-006)
wave 10   Coder server (+ OIDC client after IdP Healthy)
wave 20+  templates / optional
```

Hard enablement rule (same as ADR-006): keep `platform-coder`
`enabled: "false"` until prerequisites for the chosen phase are met — do not
rely on ApplicationSet sync-wave numbers alone as a cross-Application DAG.

```mermaid
flowchart TB
  subgraph waves [Argo convention]
    wStorage["-10 storage"]
    wOps["-5 operators"]
    wCNPG["0 CNPG cluster"]
    wIdP["5 Pocket ID"]
    wCoder["10 platform-coder"]
    wTpl["20+ templates"]
  end
  wStorage --> wOps --> wCNPG --> wIdP --> wCoder --> wTpl
  oidc[OIDC client + SopsSecret]
  url[HTTPS CODER_ACCESS_URL]
  wIdP --> oidc --> wCoder
  url --> wCoder
```

## Alternatives Considered

### Run Coder on Docker / a VM outside Kubernetes

- Pros: Simpler first bring-up; avoids chart / PVC / ingress work on the cluster
- Cons: Breaks GitOps consistency (ADR-002); separate lifecycle from Argo
  ApplicationSet / `features.yaml`; harder to share CNPG / SopsSecret patterns
- **Rejected** for the default path — Coder server belongs on the homelab k8s
  cluster under Argo

### Embedded SQLite for Coder server DB

- Pros: Fewer moving parts for a spike; no Database CR
- Cons: Weaker backup/HA next to shared CNPG; diverges from Atuin / Pocket ID
  Postgres pattern; not production-like
- **Rejected as default**; **allowed for lab spike only** with an explicit note
  to migrate to CNPG before treating the deploy as durable

### Skip OIDC initially (password / built-in auth)

- Pros: Unblocks server bring-up before Pocket ID client wiring; useful Phase A
- Cons: Diverges from `AGENTS.md` OIDC-first guidance if left undocumented
- **Allowed as Phase A** with **explicit deferral** to Pocket ID OIDC (Phase E);
  must still place the app at wave ≥ 10 after platform operators

### Deploy Coder before Pocket ID (wave &lt; 5 or enable before IdP Healthy)

- Pros: Faster if OIDC is unused
- Cons: Race when OIDC is required; violates ADR-006 consumer ordering
- **Rejected if OIDC is required.** If password-only first, still use wave
  **≥ 10** after platform operators / data plane — do not park Coder in the
  identity waves

### Terraform `helm_release` for Coder

- Pros: One apply with other platform charts
- Cons: Dual ownership vs ADR-002 / ADR-003; day-2 values/secrets belong in Git
  under Argo
- **Rejected:** Argo owns the Coder server Helm release

## Consequences

### Positive

- Self-hosted workspaces on the same GitOps path as other day-2 apps
- Aligns with ADR-002 (Argo), ADR-005 (SopsSecret), ADR-006 (Pocket ID OIDC +
  wave order)
- Prefer shared CNPG for durable server state
- Clear enable checklist so agents do not flip `enabled: "true"` early

### Negative / risks

- **Wildcard DNS / ingress** for workspace URLs is operationally complex
  (TLS, DNS, Tailscale vs public)
- **Resource cost** of workspace pods (CPU/RAM/PVC) can starve the lab without
  quotas / limits
- **OIDC callback URLs** must match HTTPS access URL exactly; misconfigured
  `CODER_ACCESS_URL` breaks login
- **PVC** for Postgres (if not on CNPG) and for workspace volumes — storage
  class / Longhorn readiness must be verified at implement time
- Official chart pin / values schema can change — implement PR owns verification

### Mitigations

- Keep `platform-coder` `enabled: "false"` until values stub, secrets, and
  access URL path exist
- Prefer CNPG Database CR for server DB; document SQLite only as spike
- Prefer Tailscale private ingress for admin UI first; defer wildcard workspace
  ingress to a later phase if needed
- Add resource quotas / limit ranges before inviting many concurrent workspaces
- Register Pocket ID redirect URIs only after the HTTPS access URL is stable

## Implementation notes

This ADR is **docs-only**. Follow-up PRs own the Application path, values,
Database CR, secrets, ingress, OIDC client, and first template.

Suggested phases:

| Phase | Work | Done when |
| --- | --- | --- |
| A | This ADR accepted | Status → Accepted |
| B | Argo app path + Helm values stub; `features.yaml` `platform-coder` at wave **10**, `enabled: "false"` | Application exists but disabled |
| C | Postgres (CNPG Database/role preferred) + DB/OIDC secrets via `SopsSecret` | Secrets + DB ready when enabled |
| D | HTTPS access URL (Tailscale preferred for admin) + enable Coder server | Server Healthy; UI reachable privately |
| E | Pocket ID OIDC client + wire Coder; callbacks match access URL | Login via Pocket ID works |
| F | First workspace template (+ quotas notes) | One template usable; templates still optional at wave **20+** |

Feature toggle name expected: **`platform-coder`** (exact `sourcePath` /
`valuesPath` left to the implement PR). Schema of `features.yaml` stays the
same; content grows. Chart version: **pin at implement time** after verifying
the official `coder/coder` chart — do not copy invented versions from this ADR.

Agents: when deploying Coder, cite **ADR-007** and place the server **after
Pocket ID** if OIDC is in scope (`AGENTS.md` Phase note).
