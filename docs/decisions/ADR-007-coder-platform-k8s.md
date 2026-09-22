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

Coder supports OIDC (and optionally GitHub OAuth / social login); this lab
uses **Pocket ID OIDC only** for Coder UI login. HTTPS
**`CODER_ACCESS_URL` / APP_URL**-style public URL is required for real OIDC
callbacks. Secrets (DB password, OIDC client secret, GitHub App / external-auth
credentials, Postgres URI) belong in **SopsSecret**, not plaintext Helm values.
Do **not** register a GitHub OAuth App for Coder UI login.

**Private repos:** Signing in with Pocket ID does **not** automatically grant
workspace agents credentials to `git clone` private GitHub repositories. That
requires a separate **Coder external auth** (GitHub App or user OAuth) path —
see Authentication below. External auth is **not** a second UI login method.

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
  access URL. GitHub OAuth / social login exists in the product but is
  **out of scope** for this lab’s UI login (see Alternatives)
- **External auth** (GitHub App or GitHub OAuth) can inject tokens into
  workspaces so agents can clone private repos — distinct from UI login
- Workspaces are **ephemeral pods** — resource quotas, default templates, and
  image pins are **out of scope** for the first implement PR beyond noting them

This ADR decides **delivery ownership, sync wave, Postgres preference, Pocket
ID–only UI login, private-repo external auth (GitHub App), and feature-toggle
defaults** — not concrete chart versions, hostnames, or the first workspace
template.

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
4. **UI login (Pocket ID only):** Enable **Pocket ID OIDC** as the **sole**
   Coder UI login path (primary and only IdP for the UI, ADR-006). Do **not**
   enable GitHub OAuth / social login for the Coder UI. Prefer **Terraform** to
   provision the Pocket ID OIDC client (+ groups); store client id/secret via
   TF-created Secret / encrypted **`SopsSecret`** (ADR-005) — never plaintext
   Helm values. Configure HTTPS
   **`CODER_ACCESS_URL` / APP_URL** (exact env/key names per chart values in
   the implement PR) before enabling OIDC callbacks — callbacks will fail on
   plain HTTP outside localhost experiments. See Authentication / OIDC below.
5. **Private GitHub repos in workspaces:** Configure Coder **external auth**
   for GitHub (prefer **GitHub App**, fine-grained org/repo install) so
   workspace agents can `git clone` private repositories. Login credentials
   ≠ clone credentials — Pocket ID signs users into the UI; GitHub App /
   external auth supplies clone tokens. Never bake PATs into template images
   or Git `values.yaml`. See Private GitHub repos below.
6. **`features.yaml`:** Add `platform-coder` (or `app-coder` if naming prefers
   app-* for non-IdP workloads — prefer **`platform-coder`** for the server)
   with `enabled: "false"` until values + secrets + access URL are ready.
   Do not enable until the Pocket ID OIDC client + external auth are configured
   (or enable in phased auth order: Phase E → F). Phase D may enable the
   server with password/spike or partial auth; full Pocket ID login +
   private-repo external auth is Phases E → F and is **not** required to flip
   `enabled` for a spike. **Phase E2 (GitHub UI login) is rejected** — do not
   schedule or implement it.
7. **Workspaces** are ephemeral pods. Note **resource quotas** and defer
   **default templates** / image policy to later phases (out of scope for the
   first ADR implement beyond stubs).
8. **Terraform:** Do **not** add Coder as a long-lived `helm_release` in
   Terraform. **Coder server Helm stays Argo** (ADR-002 / ADR-003 / this ADR).
   **Allowed TF exceptions (bootstrap / seed only — not day-2 Helm):**
   1. **Pocket ID OIDC client + groups** provisioning for Coder (Terraform
      against Pocket ID).
   2. **Fine-grained GitHub PAT** stored/seeded via Terraform as an **interim**
      private-clone credential (Phase F until GitHub App + user external auth).
   In both cases TF creates a Kubernetes Secret and/or feeds the **SopsSecret**
   path (ADR-005) — **never** put plaintext PAT or OIDC client secrets in Helm
   `values.yaml`. Optional TF ownership of Tailscale Ingress / public URL
   ConfigMap (Pocket ID pattern) remains allowed in a later PR if MagicDNS
   should stay env-derived — not required by this ADR.

### Authentication / OIDC (normative) — login to Coder UI

**UI login path (sole path for this lab):**

| Path | Role | Mechanism |
| --- | --- | --- |
| **Pocket ID** | **Only UI IdP** | OIDC (ADR-006); passkeys / lab identity |
| **GitHub OAuth / social login** | **Not used for UI** | **Rejected / deferred** — see Alternatives; do not register a GitHub OAuth App for Coder UI callbacks |

**Why Pocket ID only (not dual login):**

- **Single IdP (Pocket ID only):** Simpler UX and one callback set; GitHub
  users must have a Pocket ID account (or be provisioned). Aligns tightly with
  ADR-006. **Chosen for this lab.**
- **Dual login (Pocket ID + GitHub):** More flexible for collaborators who
  already have GitHub, but adds a second OAuth client, a second callback URI
  set, and account-linking edge cases. **Rejected** for Coder UI — keep GitHub
  for **external auth / private clone only** (Phase F), not as a login method.

**Normative rules:**

- **Sole UI IdP:** Pocket ID (`platform-pocket-id`, ADR-006) — wave **5** before
  Coder wave **10**.
- **No GitHub UI login:** Do not enable Coder GitHub OAuth / social login; do
  not create a GitHub OAuth App solely for Coder UI sign-in (Phase E2 rejected).
- **Order (Pocket ID path):** IdP Healthy (wave **5**) → provision OIDC client
  (+ groups) in Pocket ID (**prefer Terraform**) → put client credentials in
  Secret / `SopsSecret` (ADR-005; not Helm values) → enable Coder (wave
  **10**) with OIDC wired.
- **HTTPS access URL** required for Pocket ID OIDC redirect URIs (must match
  exactly).
- **Phase A deferral:** Password auth (or Coder’s built-in first-user path)
  is allowed as an explicit **Phase A** spike with OIDC deferred to Phase E;
  document the deferral in implement PR notes and keep the wave ≥ 10.
- **Secrets:** Never commit plaintext OIDC client secrets, GitHub App
  credentials, or DB passwords in Helm values; use ADR-005 `SopsSecret` (TF
  seed only until operator Healthy).

### Private GitHub repositories in workspaces (normative)

**Login ≠ clone credentials.** Signing in via Pocket ID does not by itself give
workspace agents a token to `git clone` private repos. Configure Coder
**external auth** for GitHub separately — this is **not** GitHub UI login.

| Approach | When | Notes |
| --- | --- | --- |
| **GitHub App** (preferred) | Default | Fine-grained permissions; org/repo install; installation tokens for clone/push as scoped by the App |
| **User / device OAuth** (Coder external auth) | Also supported | User connects GitHub in Coder UI (external-auth link, not social login); workspace gets a short-lived token via Coder’s external-auth flow |
| **Fine-grained PAT** | Interim only | Allowed with rotation; **TF may seed** Secret / **`SopsSecret`** (ADR-005); prefer fine-grained over classic; migrate to GitHub App + user external auth; **never** in Helm values |

**Prefer:** GitHub App (org/repo install) **plus** user external auth, as Coder
docs recommend for private repos. Document both App installation tokens and
user/device OAuth token flow in the implement PR; templates must use Coder’s
GitHub external-auth token injection — not hardcoded credentials.

**Hard rules:**

- **Never** bake PATs (or App private keys / client secrets) into template
  images, Dockerfile `ENV`, or Git `values.yaml` / Helm values in plaintext.
- Store GitHub App credentials, external-auth OAuth client secrets, and any
  interim PAT in encrypted **`SopsSecret`** (ADR-005). **TF may seed** the
  interim fine-grained PAT Secret / SopsSecret path; still never commit
  plaintext into Helm values.
- Templates / git auth: workspaces obtain tokens via Coder external auth (user
  OAuth or App installation), not from committed secrets.
- External-auth GitHub App / user OAuth must **not** be re-purposed or
  documented as a Coder UI login method.

### Deploy order (normative)

```text
wave -10  storage
wave -5   operators
wave 0    CNPG cluster
wave 5    Pocket ID (ADR-006)
wave 10   Coder server (+ Pocket ID OIDC after IdP ready; + external auth for clones)
wave 20+  templates / optional
```

Hard enablement rule (same as ADR-006): keep `platform-coder`
`enabled: "false"` until prerequisites for the chosen phase are met — do not
rely on ApplicationSet sync-wave numbers alone as a cross-Application DAG.

**Do not enable** until the Pocket ID OIDC client + external auth (GitHub App /
user OAuth for private repos) are configured — **or** enable in phased auth
order:

- **Phase E** — Pocket ID OIDC login (sole UI login)
- **Phase E2** — ~~GitHub login (social / OAuth)~~ — **rejected / deferred**;
  do not implement GitHub OAuth as Coder UI login
- **Phase F** — private-repo external auth (GitHub App + user OAuth) + first
  template — **kept**; not a UI login path

Deploy order **unchanged:** Pocket ID wave **5** → Coder wave **10**.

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
  oidc[Pocket ID OIDC + SopsSecret]
  extAuth[GitHub App / external auth for clone]
  url[HTTPS CODER_ACCESS_URL]
  wIdP --> oidc --> wCoder
  extAuth --> wTpl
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

### Pocket ID only (no GitHub UI login)

- Pros: Single IdP; one callback set; simpler account model; aligns with
  ADR-006 lab IdP default
- Cons: GitHub-native collaborators need a Pocket ID account
- **Accepted** — Coder UI login is **Pocket ID OIDC only**. GitHub remains for
  **external auth / private clone** (Phase F), not for UI sign-in

### GitHub OAuth / social login as Coder UI login (dual login or GitHub-only)

- Pros: Familiar for GitHub users; dual login would allow passkey **or** GitHub
  identity without a Pocket ID account
- Cons: Second OAuth App + callback set; account-linking edge cases; dilutes
  ADR-006 single-IdP posture for this consumer; confuses operators who may think
  GitHub UI login equals private-repo clone credentials
- **Rejected / deferred (Phase E2):** Do **not** enable GitHub OAuth as Coder UI
  login. If revisited later, require a new ADR amendment — not part of the
  default implement path. GitHub App + external auth for clones (Phase F) stays

### PAT (incl. fine-grained) baked into templates / values for private repos

- Pros: Fastest path to `git clone` private repos
- Cons: Secret sprawl; rotation pain; violates ADR-005 if in Git plaintext;
  over-privileged if classic PAT
- **Rejected as default.** Fine-grained PAT allowed **interim only** via
  `SopsSecret` + rotation (**TF may seed** the Secret / SopsSecret); prefer
  GitHub App + user external auth; never plaintext in Helm values

### Rely on UI login alone for private clone

- Pros: Appears to “just work” after sign-in
- Cons: Login identity ≠ workspace git credentials; clone of private repos
  fails without external auth (whether login was Pocket ID or, hypothetically,
  GitHub)
- **Rejected** — external auth (App / user OAuth) is mandatory for private repos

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
- **Rejected for Coder server Helm.** Argo owns the chart. **TF exceptions**
  remain for Pocket ID OIDC client + groups and interim fine-grained PAT seed
  (Secret / SopsSecret only — not Helm values).

## Consequences

### Positive

- Self-hosted workspaces on the same GitOps path as other day-2 apps
- Aligns with ADR-002 (Argo), ADR-005 (SopsSecret), ADR-006 (Pocket ID OIDC +
  wave order)
- Single UI IdP: Pocket ID passkeys only — simpler callbacks and account model
- Private-repo clone via GitHub App / external auth without baking PATs into
  images or values, and without conflating clone auth with UI login
- Prefer shared CNPG for durable server state
- Clear enable checklist so agents do not flip `enabled: "true"` early

### Negative / risks

- **Wildcard DNS / ingress** for workspace URLs is operationally complex
  (TLS, DNS, Tailscale vs public)
- **Resource cost** of workspace pods (CPU/RAM/PVC) can starve the lab without
  quotas / limits
- **OIDC callback URLs** must match HTTPS access URL exactly; misconfigured
  `CODER_ACCESS_URL` breaks Pocket ID login
- **GitHub-native users** need a Pocket ID account to reach the Coder UI
- **External auth ≠ login:** operators may assume any GitHub wiring is “login”;
  without Phase F, private clones fail even when Pocket ID login works
- **GitHub App** install / permission scope must be reviewed (org vs selected
  repos); App private key is high-value secret material
- **PVC** for Postgres (if not on CNPG) and for workspace volumes — storage
  class / Longhorn readiness must be verified at implement time
- Official chart pin / values schema can change — implement PR owns verification

### Mitigations

- Keep `platform-coder` `enabled: "false"` until values stub, secrets, and
  access URL path exist; prefer phased enable (E → F) if OIDC and external auth
  are not ready at once
- Prefer CNPG Database CR for server DB; document SQLite only as spike
- Prefer Tailscale private ingress for admin UI first; defer wildcard workspace
  ingress to a later phase if needed
- Add resource quotas / limit ranges before inviting many concurrent workspaces
- Register Pocket ID OIDC redirect URIs only after the HTTPS access URL is stable
- Prefer GitHub App + user external auth; interim PAT only in `SopsSecret`
  (TF seed OK) with rotation; never in template images or Helm/Git values
- Document explicitly in implement PR notes: **no GitHub UI login**; GitHub is
  for external auth / private clone only

## Implementation notes

This ADR is **docs-only**. Follow-up PRs own the Application path, values,
Database CR, secrets, ingress, Pocket ID OIDC client, external auth
(GitHub App), and first template. Do **not** implement GitHub OAuth as Coder
UI login.

Suggested phases:

| Phase | Work | Done when |
| --- | --- | --- |
| A | This ADR accepted | Status → Accepted |
| B | Argo app path + Helm values stub; `features.yaml` `platform-coder` at wave **10**, `enabled: "false"` | Application exists but disabled |
| C | Postgres (CNPG Database/role preferred) + DB / OIDC / GitHub App (external auth) secrets via `SopsSecret` | Secrets + DB ready when enabled |
| D | HTTPS access URL (Tailscale preferred for admin) + enable Coder server | Server Healthy; UI reachable privately |
| E | Pocket ID OIDC client (+ groups; **prefer TF**) + wire Coder; callbacks match access URL | Login via Pocket ID works (sole UI login) |
| E2 | ~~GitHub OAuth / social login for UI~~ | **Rejected / deferred** — do not implement |
| F | Private-repo auth (prefer GitHub App + user OAuth; interim fine-grained PAT **TF-seeded** Secret/SopsSecret OK) + first workspace template (+ quotas notes) | Private `git clone` works in a workspace; one template usable; templates still optional at wave **20+** |

Feature toggle name expected: **`platform-coder`** (exact `sourcePath` /
`valuesPath` left to the implement PR). Schema of `features.yaml` stays the
same; content grows. Chart version: **pin at implement time** after verifying
the official `coder/coder` chart — do not copy invented versions from this ADR.

Agents: when deploying Coder, cite **ADR-007** and place the server **after
Pocket ID** if OIDC is in scope (`AGENTS.md` Phase note). Plan **Pocket ID–only
UI login** and separate **Phase F** private-clone auth (prefer GitHub App /
external auth; interim fine-grained PAT OK). **TF exceptions:** Pocket ID OIDC
client + groups, and interim fine-grained PAT seed — TF creates Secret / feeds
SopsSecret (ADR-005); Coder Helm stays Argo; never plaintext secrets in Helm
values. Do not treat login as clone credentials; do not enable GitHub OAuth as
UI login.
