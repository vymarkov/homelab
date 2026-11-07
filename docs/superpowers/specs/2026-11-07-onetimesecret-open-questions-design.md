# Design: ADR-028 open questions + ADR-026 layered values

- **Date:** 2026-11-07
- **Status:** approved; plan at docs/superpowers/plans/2026-11-07-onetimesecret-open-questions-plan.md
- **Related:** [ADR-028](../../decisions/ADR-028-onetimesecret.md),
  [ADR-026](../../decisions/ADR-026-verdaccio-npm-registry.md),
  [ADR-019](../../decisions/ADR-019-shared-platform-namespaces.md),
  [ADR-005](../../decisions/ADR-005-sops-in-cluster.md),
  [ADR-006](../../decisions/ADR-006-pocket-id-oidc-deploy-order.md),
  [ADR-023](../../decisions/ADR-023-mailpit-k3d.md),
  [issue #67](https://github.com/vymarkov/k8s-homelab/issues/67)

## Problem

ADR-028 is Proposed with open questions **Q6–Q12** (and earlier closed
choices that this session reopened). The implement PR must not guess. This
spec records owner answers and the amendments needed before planning code.

## Goals

1. Close ADR-028 Q6–Q12 with explicit decisions.
2. Amend ADR-028 where this session changed closed choices (namespace,
   Ingress, Reloader, Secret layout, ConfigMap name, profile enablement).
3. Amend ADR-026 so profile overlays can layer extra Helm `valueFiles`.
4. Keep day-2 delivery: Argo app-template + TF for ConfigMap / OIDC / no
   app `helm_release`.

## Non-goals

- Implementing Helm/TF/ApplicationSet in this docs pass (follows
  `writing-plans` after spec approval).
- Public Internet / Cloudflare exposure.
- Shared lab Redis TODO; official OTS Helm chart; oauth2-proxy in front.
- Valkey backups; enabling CNPG `backups.enabled` for account restore.
- Verifying Tailscale Ingress XFF overwrite (still UNVERIFIED; same gap as
  Verdaccio in ADR-026).

## Locked answers (Q6–Q12 + reopenings)

| ID | Topic | Decision |
| --- | --- | --- |
| Q6 | SMTP | **C:** Mailpit on k3d; **Resend SMTP** on prod. `FROM_EMAIL=secrets@lazyorange.xyz`. Domain **verified** in Resend (eu-west-1, sending on) as of 2026-11-07. Free tier 100/day, 3000/mo is enough for lab use. |
| Q7 | Overlays | Enable **k3d and prod** in the implement PR (amends ADR “prod stays off”). DR follows prod overlay file sharing unless called out otherwise. |
| Q8 | Homepage | Group **`Tools`**. |
| Q9 | Trusted proxy | **`TRUSTED_PROXY_ENABLED=true`**, `MODE=depth`, `DEPTH=1`. |
| Q10 | `AUTH_REQUIRED` | **`false`** — anonymous create/reveal; Tailscale is the edge gate. |
| Q11 | Reloader | **Yes** — annotations on OTS and Valkey. Feasible because the app moves to `platform-apps` (Reloader already watches that ns). |
| Q12 | Secrets | **One** Secret `onetimesecret` for app + Valkey (HKDF root visible to Valkey pod). |
| Reopen | Namespace | **`platform-apps`** (not dedicated `onetimesecret` ns). |
| Reopen | Ingress | **Chart Ingress** (Atuin-style), with per-profile host via layered values (not TF Ingress). |
| Naming | ConfigMap | **`onetimesecret-config`** (not `onetimesecret-public`) — keys `HOST`, `OIDC_ISSUER`. |

## Approach chosen

**Amend ADR-028 for `platform-apps` + owner Q6–Q12 answers**, and **amend
ADR-026 for layered `valueFiles`**, rather than shipping ADR-028 as
originally written (dedicated ns, no SMTP, `AUTH_REQUIRED=true`, split
Valkey Secret, Reloader off, prod overlay off).

Rejected for this pass:

| Approach | Why not |
| --- | --- |
| Ship ADR-028 text unchanged | Conflicts with owner answers |
| Hybrid (platform-apps + split Secrets / AUTH_REQUIRED=true) | Owner chose single Secret and AUTH_REQUIRED=false |
| TF Ingress + `ts_suffix` without ADR-026 change | Superseded once layered values unlock per-env chart hosts |
| Put `HOST`/`OIDC_ISSUER` only in Helm values | Drift vs Pocket ID URL; keep TF ConfigMap |
| Argo UI/CLI Helm parameter overrides | Not GitOps; drifts |

## Design

### Placement and delivery

- Application name `app-onetimesecret`; `sourceKind: helm`; chart
  **bjw-s app-template 4.6.2**; image
  `docker.io/onetimesecret/onetimesecret:v0.26.19` (digest as in ADR-028).
- Namespace **`platform-apps`**, `createNamespace: "false"`. All objects
  `onetimesecret` or `onetimesecret-*` (ADR-019). No Terraform
  `kubernetes_namespace` for OTS.
- Same Application: OTS Deployment + dedicated Valkey StatefulSet (1Gi,
  AOF, `requirepass`, Valkey **8.1.11**), securityContext and probes as in
  ADR-028 Decision 3 (uid 1001 / 999, startup/init as documented).
- SQL: shared CNPG `Database` + role `onetimesecret`, citext on the
  Database CR; secrets/database wave **5**; app wave **10**.
- Homepage ApplicationSet block: group **Tools**.
- Features: base entries `enabled: "false"`; **`features.k3d.yaml` and
  `features.prod.yaml`** turn the OTS apps on in the implement PR.

### ADR-026 amendment — layered value files

**Overlay rule (new):** an overlay entry may include:

- `name` (required)
- `enabled` (required)
- optional `valueFiles`: list of basenames under the app’s `valuesPath`

Semantics for helm apps:

1. Always load base `$values/{{valuesPath}}/{{valueFile}}` from
   `features.yaml`.
2. Then, in order, load each overlay `valueFiles[]` entry as
   `$values/{{valuesPath}}/<basename>`.
3. Helm merge: later files override earlier on conflicts.

CI (`scripts/check-features-overlays.sh`): allow only those keys; reject
unknown keys; require every `valueFiles` basename to exist under the
base entry’s `valuesPath` (resolve `name` → base `valuesPath`).

ApplicationSet `templatePatch`: build `helm.valueFiles` as base
`valueFile` plus any merged overlay `valueFiles`.

Directory/`sourceKind` apps ignore `valueFiles` (CI should fail if set on
a non-helm entry).

**OTS usage:** shared `values.yaml` (image, Valkey, probes, common env);
`values-k3d.yaml` / optional `values-prod.yaml` override Ingress host (and
any other thin deltas) so MagicDNS names do not collide across clusters.

### Ingress, HOST, OIDC

- **Chart** Tailscale Ingress (`ingressClassName: tailscale`), host from
  layered values (per profile).
- Terraform ConfigMap **`onetimesecret-config`** in `platform-apps` with
  `HOST` and `OIDC_ISSUER` (`OIDC_ISSUER = local.pocket_id_app_url`, no
  trailing slash). `HOST` must equal the Ingress host used for that
  cluster (including any `ts_suffix` or profile-specific hostname).
- Pocket ID: group `onetimesecret-users`, client `onetimesecret`,
  callback `https://<HOST>/auth/sso/oidc/callback`. TF Secret
  `onetimesecret-oidc` when `pocketid_oidc_enabled && onetimesecret_enabled`
  (or equivalent flag gating TF objects without a dedicated ns).

### Auth and mail

- Full mode + native OIDC: `AUTHENTICATION_MODE=full`,
  `AUTH_SSO_ENABLED=true`, `AUTH_SSO_ONLY=true`, `AUTH_SIGNUP=false`,
  `AUTH_EMAIL_AUTH_ENABLED=false`, **`AUTH_REQUIRED=false`**.
- Trusted proxy: `TRUSTED_PROXY_ENABLED=true`, `TRUSTED_PROXY_MODE=depth`,
  `TRUSTED_PROXY_DEPTH=1`.
- **k3d SMTP:** Mailpit (ADR-023) — `EMAILER_MODE=smtp` to Mailpit service.
- **prod SMTP:** Resend — `SMTP_HOST=smtp.resend.com`, username `resend`,
  password = API key in Secret, `FROM_EMAIL=secrets@lazyorange.xyz`,
  TLS/port per Resend SMTP docs (prefer 587 STARTTLS or 465 SMTPS as
  proven in implement).
- `AUTH_AUTOVERIFY=true` in v1 while password email-auth stays off.
- Pocket ID users in `onetimesecret-users` must have email verified in
  Pocket ID before colonel promotion is effective.

### Secrets and Reloader

- Encrypted **`SopsSecret` → Secret `onetimesecret`**: single Secret for
  OTS and Valkey. Includes HKDF/`AUTH_*`/`ACCOUNT_ID_SECRET`, `VALKEY_URL`,
  Valkey conf password material (`valkey.conf` and/or `VALKEY_PASSWORD`),
  DB URIs, and prod Resend API key (SMTP password). OTS and Valkey both
  consume it; **Valkey can read `SECRET`**.
- TF **`onetimesecret-oidc`**: OTS only.
- CNPG role Secret in `postgresql` ns unchanged pattern.
- Reloader annotations: OTS lists `onetimesecret`, `onetimesecret-oidc`,
  `onetimesecret-config`; Valkey lists `onetimesecret`. No copy of
  Reloader Role; no change to Reloader `namespaces` list.

### Error handling / ops notes

- Cluster or Valkey PVC loss destroys unread pastes; no Valkey backup.
- `SECRET` rotation still follows upstream runbook + `SECRET_PREVIOUS`.
- Sharing a link still shares the payload with whoever has the URL
  (anonymous reveal with `AUTH_REQUIRED=false`).
- Resend free-tier daily/monthly caps; lab volume expected to stay well
  under limits.
- Terraform apply for ConfigMap / OIDC Secret **before** merge that
  enables the Application (`createNamespace: "false"` on shared ns is
  already true for `platform-apps`).

## Testing (implement PR evidence)

- k3d: app Healthy; anonymous share/reveal; SSO login with verified Pocket
  ID user; Mailpit receives a test mail if exercised.
- ConfigMap `HOST`/`OIDC_ISSUER` match Ingress and discovery issuer.
- Reloader: change ConfigMap or Secret → pod restart (or document manual
  check).
- Prod: Resend send path with `secrets@lazyorange.xyz` (operator).
- ADR-026: overlay with `valueFiles` merges; CI script rejects illegal
  overlay keys; offline ApplicationSet render includes both value files.

## Doc follow-ups (same initiative)

1. This design spec (committed).
2. Patch ADR-028 Decision / Open questions / Consequences to match this
   table.
3. Patch ADR-026 overlay rule + note ApplicationSet/CI implement work.
4. Implementation plan via `writing-plans` after user approves this file.

## Open items for the plan only (not undecided product choices)

- Exact SMTP port/TLS flags proven against Resend from the OTS image.
- Exact key layout inside the single Secret (`valkey.conf` vs split keys)
  while preserving “one Secret object.”
- Whether `onetimesecret_enabled` TF flag still gates ConfigMap/OIDC when
  namespace is shared (recommend yes, same as other apps’ TF objects).
