# Vaultwarden implementation (ADR-041) — design

Date: 2026-12-06. Status: **draft; OQ1–OQ4 follow the recommendations (owner, in the
implementation thread, 2026-12-06); OQ5 and OQ6 are still open**. Implements [ADR-041](../../decisions/ADR-041-bitwarden-vaultwarden.md)
(merged in PR #76, commit `659761c`) for issue #71. Plan:
[2026-12-06-vaultwarden-implementation.md](../plans/2026-12-06-vaultwarden-implementation.md).

## Intent

Run Vaultwarden 1.37.5 on the k3d sandbox exactly as ADR-041 decided
(D1–D14), and prove a restore of its database **and** its `/data` PVC before
any prod overlay. Prod and DR stay off; turning prod on is a later owner step.

## Goals

- Every object ADR-041 lists exists on k3d, owned by the layer the ADR names
  (Terraform: namespace, Tailscale Ingress, `vaultwarden-public` ConfigMap,
  Pocket ID client + group + `vaultwarden-oidc` Secret; Argo: CNPG Database +
  role, SopsSecrets, the app-template workload).
- Login works only through Pocket ID (`SSO_ONLY=true`); a verified member of
  `vaultwarden-users` gets a vault on first login; everyone else is refused.
- The ADR rollout gate is met: a **tested** restore of the `vaultwarden`
  database and of `/data` (`rsa_key.pem`, attachments, Sends), written down
  as a runbook, with evidence in the PR.

## Non-goals

- Prod or DR enablement (`features.prod.yaml`, `disaster-recovery-test.yaml`
  stay off; the owner flips prod later).
- Garage/S3 as the attachment store (not possible on the official image,
  ADR-041 U3).
- A custom Vaultwarden image, Bitwarden Directory Connector, Public API.
- Fixing CNPG backups on **prod** (separate work if the owner wants it before
  prod enablement; see OQ4).

## What changed since ADR-041 was written

The ADR is the source of truth for **what**. These repo facts on `master`
(2026-12-06) change **how**; each one is a deliberate deviation from the ADR
text and needs owner sign-off (OQ list).

| # | ADR text | `master` today | Resolution in this design |
| --- | --- | --- | --- |
| R1 | D3: three rows `app-vaultwarden-database`, `app-vaultwarden-secrets`, `app-vaultwarden` | #119: app SopsSecrets go through `secretsPath` on the app row; a separate `*-secrets` Application is a red flag in `.agents/skills/adding-an-app` | **Two rows**: `app-vaultwarden-database` (directory, ns `postgresql`, wave 4) and `app-vaultwarden` (helm, `secretsPath: argocd/apps/vaultwarden/secrets`, wave 10) |
| R2 | D4: TF creates the namespace when `vaultwarden_enabled`; D11: add `vaultwarden` to Reloader | `argocd/platform/reloader/values.yaml` is shared by every cluster; `scripts/check-reloader-namespaces.sh` requires each listed namespace to **always** exist (a missing one fails the `platform-reloader` sync) | Namespace `vaultwarden` gated on `var.argocd_enabled` (Pocket ID / Coder pattern), so it exists wherever Reloader runs; every other TF object gated on `var.vaultwarden_enabled`. Check script learns `vaultwarden`. Cost: an empty namespace on prod (**OQ2**) |
| R3 | F3: CNPG backups fail (`no backup section`), nothing restorable | k3d now has `backups.enabled: true` to Garage (`argocd/platform/cnpg-cluster/values-k3d.yaml`, `postgresql_backup_enabled = true` in `examples/complete`) | Re-check live first (plan Task 0). If base backups and WAL archiving work, the DB restore uses CNPG barman; if not, fixing k3d backups is a blocker or the owner picks the `pg_dump` CronJob the ADR allows (**OQ4**) |
| R4 | "tested restore of the PVC" — no mechanism named | Repo has no volume-backup tool (no Velero / VolSync / k8up / restic) | New: CronJob `vaultwarden-data-backup` that tars `/data` (minus `icon_cache`) to S3 bucket `vaultwarden-backup` (Garage on k3d), plus a restore Job. Needs owner choice (**OQ1**) and a TF-seeded S3 Secret, which is a new secret exception (**OQ3**) |
| R5 | D10: Argon2id `ADMIN_TOKEN` SopsSecret | The PHC must be produced from a plaintext that only the owner keeps (offline pack, Q10); an agent must never see it | `ADMIN_TOKEN` reads Secret `vaultwarden-admin` with `optional: true`: absent → `/admin` disabled. The owner creates the SopsSecret (`read -rs` + `sops set`) when they want `/admin` |
| R6 | D14: prod SMTP SopsSecret `vaultwarden-smtp`; k3d Mailpit | prod stays off in v1; relay credentials exist only with the owner | k3d: ConfigMap `vaultwarden-smtp` in `examples/complete/mailpit.tf` (same trick as `pocket-id-smtp`). Workload `envFrom` both ConfigMap and Secret `vaultwarden-smtp`, each `optional: true`. The prod SopsSecret is added by the owner at prod enablement |
| R7 | "Database CR + role" | Roles live in the shared `argocd/platform/cnpg-cluster/values.yaml` (prod too). A role whose `passwordSecret` does not exist on a cluster is a prod risk (adding-an-app skill) | Enable `app-vaultwarden-database` in the **base** `features.yaml` (like `platform-pocket-id-database`), so the role Secret exists wherever the role does; off in the DR overlay. Cost: empty DB + role on prod (**OQ5**) |

## Architecture

```text
Pocket ID (ns pocket-id) ── OIDC, issuer = pocket-id APP_URL (MagicDNS HTTPS)
        ▲
        │ SSO_AUTHORITY
Tailscale Ingress (TF) ──► Service app-vaultwarden:80 ──► Deployment app-vaultwarden (1 replica, Recreate)
  host vaultwarden${ts_suffix}                              │ env: ConfigMap vaultwarden-public (TF)
                                                            │      Secret vaultwarden-oidc (TF)
                                                            │      Secret vaultwarden-db (SopsSecret)
                                                            │      Secret vaultwarden-admin (owner, optional)
                                                            │      ConfigMap/Secret vaultwarden-smtp (optional)
                                                            ├─► PVC vaultwarden-data (RWO 2Gi, local-path) at /data
                                                            └─► CNPG postgresql-rw.postgresql:5432/vaultwarden
CronJob vaultwarden-data-backup (podAffinity → same node, PVC read-only) ──► S3 vaultwarden-backup
CNPG barman (k3d: Garage s3://cnpg/cluster/postgresql) — base backup + WAL
```

### Object ownership

| Object | Namespace | Owner | Gate |
| --- | --- | --- | --- |
| Namespace `vaultwarden` | — | TF `terraform/vaultwarden.tf` | `argocd_enabled` (R2) |
| ConfigMap `vaultwarden-public` (`DOMAIN`, `SSO_AUTHORITY`, `INGRESS_HOST`) | vaultwarden | TF | `argocd_enabled && vaultwarden_enabled` |
| Ingress `vaultwarden` (class `tailscale`, Homepage annotations, group Security) | vaultwarden | TF | `… && tailscale_operator_enabled` |
| `pocketid_group.vaultwarden_users`, `pocketid_client.vaultwarden` (confidential, PKCE, `allowed_user_groups`) | — | TF `terraform/pocketid-oidc.tf` | `pocketid_oidc_enabled && vaultwarden_enabled` |
| Secret `vaultwarden-oidc` (`client_id`, `client_secret`) | vaultwarden | TF (Coder/OTS exception) | same |
| S3 bucket `vaultwarden-backup` + Secret `vaultwarden-backup-s3` | vaultwarden | TF (Verdaccio pattern) | `vaultwarden_enabled && object storage on` (OQ1/OQ3) |
| NetworkPolicy: Garage allow from ns `vaultwarden` | garage | TF `network-policies.tf` | `network_policies_enabled && vaultwarden_enabled` |
| ConfigMap `vaultwarden-smtp` (Mailpit) | vaultwarden | `examples/complete/mailpit.tf` | `mailpit_enabled` |
| `Database` `vaultwarden` + SopsSecret `postgresql-vaultwarden-role` | postgresql | Argo `app-vaultwarden-database` (`argocd/vaultwarden/`) | features row |
| Role `vaultwarden` in `cluster.roles` | postgresql | Argo `platform-cnpg-cluster-helm` | always (R7) |
| SopsSecret `vaultwarden-db` (`DATABASE_URL`) | vaultwarden | Argo `app-vaultwarden` via `secretsPath` | features row |
| Deployment, Service, PVC, backup CronJob | vaultwarden | Argo `app-vaultwarden` (app-template 4.6.2) | k3d overlay only |

### Workload contract (app-template values)

- Image `ghcr.io/dani-garcia/vaultwarden:1.37.5-alpine@sha256:bbe684a02d6b0db54256ff88eac9754f4519284a7b26314afc241fd7d0918191`.
- `controllers.main.strategy: Recreate`, `replicas: 1`, annotations
  `secret.reloader.stakater.com/reload: "vaultwarden-db,vaultwarden-oidc,vaultwarden-admin,vaultwarden-smtp"`,
  `configmap.reloader.stakater.com/reload: "vaultwarden-public,vaultwarden-smtp"`.
- Env (ADR "Intended env"): `DOMAIN` and `SSO_AUTHORITY` from
  `vaultwarden-public`; `DATABASE_URL` from `vaultwarden-db`;
  `SSO_CLIENT_ID` / `SSO_CLIENT_SECRET` from `vaultwarden-oidc`;
  `ADMIN_TOKEN` from `vaultwarden-admin` (`optional: true`);
  literals `SSO_ENABLED=true`, `SSO_ONLY=true`, `SSO_SIGNUPS_ALLOWED=true`,
  `SSO_SCOPES="openid profile email offline_access"`, `SSO_PKCE=true`,
  `SSO_ALLOW_UNKNOWN_EMAIL_VERIFICATION=false`, `SIGNUPS_ALLOWED=false`,
  `IP_HEADER=X-Forwarded-For`, `ROCKET_PORT=80`, `DATA_FOLDER=/data`.
  **Not set:** `IP_HEADER_TRUSTED_PROXIES`, `SIGNUPS_DOMAINS_WHITELIST`,
  `SSO_AUTH_ONLY_NOT_SESSION`, `ROCKET_TLS`.
- `envFrom`: ConfigMap `vaultwarden-smtp` and Secret `vaultwarden-smtp`, both
  `optional: true`.
- Probes: liveness/readiness/startup `GET /alive` on port 80.
- Resources: requests `cpu 50m / memory 128Mi`, limits `cpu 1 / memory 512Mi`
  (PBKDF2 600k spikes CPU at login; ADR U13 demands limits).
- `defaultPodOptions.automountServiceAccountToken: false`,
  `enableServiceLinks: false`. Chart ingress **off**.
- `persistence.data`: PVC `ReadWriteOnce`, `2Gi`, `local-path`, mounted at
  `/data`, annotated `argocd.argoproj.io/sync-options: Delete=false,Prune=false`
  (Argo ignores Helm's `resource-policy: keep`), so an Argo prune or app
  delete does not drop the vault files.

## Backup and restore design

Two stores, restored together to one point in time.

1. **Database.** CNPG barman base backups + WAL in the cluster's object store
   (k3d: Garage `s3://cnpg/cluster/postgresql`). A restore of **one** database
   on the shared cluster:
   1. Recover a **side** Cluster `vw-restore` in a throwaway namespace
      (`vaultwarden-restore`) from the same object store with
      `bootstrap.recovery` and `recoveryTarget.targetTime` = the timestamp of
      the `/data` archive being restored. The side cluster has **no**
      `backup` section (it must never write into the source path).
   2. Scale `app-vaultwarden` to 0 (Argo: disable auto-sync for the app first,
      or the selfHeal reverts the scale).
   3. `pg_dump -Fc vaultwarden` from the side cluster →
      `pg_restore --clean --if-exists --no-owner --role=vaultwarden` into the
      shared cluster's `vaultwarden` database.
   4. Delete the side cluster and its namespace.
   If the owner picks the ADR's alternative (OQ4), step 1 is replaced by a
   `pg_dump` CronJob artifact in S3 and steps 3–4 stay.
2. **Files (`/data`).** CronJob `vaultwarden-data-backup` (daily, plus a manual
   `kubectl create job --from=cronjob/...`): pod affinity to the Vaultwarden
   pod (RWO is per node), PVC mounted **read-only**, `tar` of `/data`
   excluding `icon_cache/` and `tmp/`, upload
   `s3://vaultwarden-backup/data/<UTC timestamp>.tar.gz` with a `.sha256`
   sibling. Image: the `amazon/aws-cli` pin already used by
   `docs/runbooks/verdaccio-restore-job.yaml`. Restore Job: workload scaled to
   0, download one archive, verify sha256, wipe and untar into the PVC,
   preserve ownership.
3. **Consistency rule.** Attachments and Sends are files keyed by DB rows.
   Restore the DB to the archive's timestamp (PITR) so rows and files match;
   a file without a row is harmless, a row without a file is a broken
   attachment.
4. **Offline pack (D12/Q10).** Not automated: an owner checklist in the
   runbook (age key, Tailscale OAuth, Pocket ID first-admin passkey, VW admin
   token plaintext, VW master password). No secret value appears in Git, PRs
   or logs.

### Restore drill — acceptance criteria (the rollout gate)

On the k3d sandbox (owner machine, never cloud):

- Seed: a verified `vaultwarden-users` member logs in via SSO, creates one
  login item, one item with a ~100 KiB attachment, and one file Send. Record
  (no secrets): row counts of `users`, `ciphers`, `attachments`, `sends`;
  sha256 of `rsa_key.pem` and of each file under `attachments/` and `sends/`.
- Back up: one completed CNPG `Backup` (or `pg_dump` artifact) **and** one
  `/data` archive taken after seeding; then create one more item ("after
  backup") to prove the PITR target excludes it.
- Damage: scale to 0, `DROP` and recreate the `vaultwarden` database
  (empty, owned by `vaultwarden`), delete the PVC contents.
- Restore both per the runbook; scale to 1.
- Pass when: counts and hashes equal the seed record; the "after backup" item
  is absent; `rsa_key.pem` hash unchanged (existing client sessions stay
  valid: a logged-in browser session survives without re-login); the
  attachment downloads and opens; the owner (or the test user) logs in via SSO
  and sees the items. Evidence goes into the PR in the `testing-app-changes`
  shape.

## Test plan (maps to ADR-041 "Test plan")

| ADR row | Proof |
| --- | --- |
| 1 lint/template/kubeconform | `helm lint` + `helm template` app-template 4.6.2 with the values; kubeconform `-strict` 1.32; all `scripts/check-*.sh` / `test-*.sh` |
| 2 SSO rules | unverified Pocket ID user → "Email is not verified…"; verified member of `vaultwarden-users` → vault created; non-member → refused by Pocket ID; login page has no password form |
| 3 client IP | two tailnet devices → two distinct `100.x` in Vaultwarden logs |
| 4 websocket | `/notifications/hub` → `101 Switching Protocols` through the Tailscale Ingress |
| 5 restore drill | section above |
| extra | Reloader: change `vaultwarden-public` / `vaultwarden-db` → pod rolls (`last-reloaded-from`); `/admin` returns 404/disabled while `vaultwarden-admin` is absent |

## Open questions for the owner

| # | Question | Recommendation |
| --- | --- | --- |
| OQ1 | `/data` backup mechanism | CronJob + S3 tarball (R4). Alternatives: (b) backup sidecar in the VW pod; (c) manual export only (`kubectl exec … tar`) documented in the runbook — no automation, weaker gate |
| OQ2 | Namespace `vaultwarden` always present (gated on `argocd_enabled`) so Reloader can list it | Yes (R2). Alternative: keep D4 gating and drop D11 (no Reloader) |
| OQ3 | New TF-seeded Secret `vaultwarden-backup-s3` (Garage keys) — a new entry in `docs/agents/secret-exceptions.md` | Yes, same shape as the Verdaccio S3 exception |
| OQ4 | If k3d CNPG backups are still broken in Task 0: fix them first, or use a per-app `pg_dump` CronJob | Fix CNPG k3d backups if the cause is small; otherwise `pg_dump` CronJob |
| OQ5 | `app-vaultwarden-database` enabled in the base features (empty DB + role on prod) | Yes (R7), same as Pocket ID |
| OQ6 | New Tailscale host `vaultwarden-<env>` on the sandbox costs one Let's Encrypt certificate (testing skill: ask first). Also: which Pocket ID test accounts may the agent use (one verified member, one unverified user, one non-member)? | Approve one host; owner names or creates the three test users |

## Owner answers

| # | Status | Answer |
| --- | --- | --- |
| OQ1 | decided | CronJob + S3 tarball, as recommended |
| OQ2 | decided | Namespace `vaultwarden` present whenever Argo is |
| OQ3 | decided | `vaultwarden-backup-s3` as a TF-seeded exception, Verdaccio pattern |
| OQ4 | decided | Check live first; fix k3d CNPG backups if they are broken. Checked on a new k3d sandbox: WAL archiving and an on-demand base backup to Garage work. Separate finding: `argocd/postgresql/backup.yaml` names cluster `postgresql-cluster` (does not exist), so that Backup stays `pending`; not fixed here |
| OQ5 | decided | Base-enabled `app-vaultwarden-database`: prod gets an empty database and role; the role's password SopsSecret ships next to it (#156) |
| OQ6 | decided | New Tailscale host `vaultwarden-<env>` approved; the agent creates the three Pocket ID test accounts on k3d through the admin API and deletes them after the checks |
| Q7 | decided | No SMTP and no `ADMIN_TOKEN` for now; the owner creates `vaultwarden-admin` / `vaultwarden-smtp` before prod if wanted |
| Q8 | decided | The repo's existing `dr-test` CI job may run on these PRs; agent-run cluster tests stay on the owner's sandbox |
