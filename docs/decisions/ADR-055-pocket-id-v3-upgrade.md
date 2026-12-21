# ADR-055: Upgrade Pocket ID from v2.15.0 to v3

- Status: Proposed
- Date: 2026-12-21
- Deciders: owner
- Related:
  - [ADR-006](ADR-006-pocket-id-oidc-deploy-order.md) (Pocket ID IdP on CNPG,
    Terraform Layer 3 clients, seed group for the v2 401 race)
  - [ADR-015](ADR-015-stakater-reloader.md) (Reloader annotations)
  - [ADR-023](ADR-023-mailpit-k3d.md) (k3d-only `pocket-id-smtp` ConfigMap)
  - [ADR-034](ADR-034-public-homelab-repo.md) (public repo, private
    deployment repo; `argocd_code_revision`)
  - [ADR-040](ADR-040-consumer-overlay-values.md) (private overlay values)
  - [ADR-052](ADR-052-eso-sops-provider.md) (Pocket ID DB URI and encryption
    key are ExternalSecrets)
  - ADR-037 (Pocket ID operator; open as
    [Forgejo PR #2](https://forgejo.tailc64409.ts.net/vymarkov/homelab/pulls/2)).
    Its owner answers (2026-12-21) chose "Pocket ID v3 first, then the
    operator". This ADR is that v3 step.

## Context

The lab runs Pocket ID `v2.15.0`. pocket-id-operator 1.2.0 supports only
`>=v3.0.0 <v4.0.0`, so ADR-037 cannot start before this upgrade. The v2→v3
upgrade migrates the database in place. The only way back to v2 is a backup
restore.

### Findings (checked 2026-12-21)

**Upstream**

- Latest release: **v3.3.0**. Image `ghcr.io/pocket-id/pocket-id:v3.3.0`
  exists (index digest
  `sha256:61e663242502fd0db1207219b3837ac08e6cfa3b82c5391b22852a5fd758aa75`,
  amd64 and arm64). The default v3 image is distroless (UID/GID 65532, no
  shell); `-debian` has a shell
  ([Upgrade to v3](https://pocket-id.org/docs/setup/upgrade-to-v3)).
- Direct v1 or v2 → v3 is the documented path. The guide names no
  intermediate v3 version and no minimum v2 version.
- Rollback: "There's no way back from v3 to v2 except restoring it" (the
  backup). `ENCRYPTION_KEY` must stay the same.
- First v3 start downloads the upgrade tool from GitHub
  (`pocket-id/upgrade`), checks it against a built-in checksum, and runs it
  once. Until then every page answers `503`. Air-gapped installs mount the
  original `pocket-id-upgrade_linux_<arch>.gz` at `/app/`. The tool runs
  from `$TMPDIR` or `/tmp`, then falls back to the cache folder (v3.3.0).
- New cache folder `/app/cache` (GeoLite, default avatars; no backup
  needed). `/app/data` and `/app/cache` must be writable by 65532.
- `FILE_BACKEND` defaults to `filesystem`; `database`, `s3` and
  `shared-filesystem` also exist. The official chart sets `database`
  ([Database and storage](https://pocket-id.org/docs/setup/database)).
- PostgreSQL: `DB_CONNECTION_STRING` must be a `postgres://` or
  `postgresql://` URL.
- Plain `http://` callbacks are refused except localhost / loopback
  (`ALLOW_INSECURE_CALLBACK_URLS` overrides).
- Env changes that touch this lab: `EMAIL_ONE_TIME_ACCESS_AS_UNAUTHENTICATED_ENABLED=true`
  becomes `EMAIL_LOGIN_CODES=enabled`; `EMAIL_LOGIN_NOTIFICATION_ENABLED` is
  gone; with `UI_CONFIG_DISABLED=true`, `SMTP_ENABLED` must be set by hand;
  admins get email login codes only with `EMAIL_LOGIN_CODES_FOR_ADMINS`.
  App-setting env vars now always win over the UI.
- API: admin endpoints move under `/api/admin/` (for example
  `/api/admin/users`); client endpoints drop `oidc`
  (`/api/admin/clients`); `/api/oidc/token` and other sign-in endpoints stay.
  Errors become `application/problem+json`.
- `STATIC_API_KEY` authenticates without the synthetic user in v3.0.0, so
  the v2 401 race that ADR-006's seed group works around does not exist on
  v3 ([v3.0.0](https://github.com/pocket-id/pocket-id/releases/tag/v3.0.0)).
  The docs do not list the scopes of the static key.
- Terraform: official provider `pocket-id/pocketid` 3.x "works with Pocket
  ID v3. Keep using provider 2.x with Pocket ID v2." Migration from
  `trozz/pocketid` is `terraform state replace-provider trozz/pocketid
  pocket-id/pocketid`; resource names stay `pocketid_client` /
  `pocketid_group`
  ([provider README](https://github.com/pocket-id/terraform-provider-pocketid)).
  Latest 3.1.0 (2026-12-16).
- Edition: Pocket ID and the provider are open source. No paid tier.

**This repo**

- `argocd/apps/pocket-id/values.yaml`: bjw-s `app-template` 4.6.2, image
  `ghcr.io/pocket-id/pocket-id:v2.15.0`, one replica, **no volume**: uploads
  (app logos, avatars) live on the container filesystem and are lost on
  every pod restart today. No `readOnlyRootFilesystem`.
- The workload reads Secrets `pocket-id-db` (`DB_CONNECTION_STRING`,
  ExternalSecret), `pocket-id-encryption` (ExternalSecret),
  `pocket-id-static-api` (Terraform) and ConfigMaps `pocket-id-public`
  (Terraform) and `pocket-id-smtp` (k3d only, `optional: true`). Reloader
  annotations already list all five; Reloader watches `pocket-id`.
- `examples/complete/mailpit.tf` `pocket-id-smtp`: `UI_CONFIG_DISABLED`,
  `SMTP_*`, `EMAIL_ONE_TIME_ACCESS_AS_UNAUTHENTICATED_ENABLED=true`,
  `EMAIL_LOGIN_NOTIFICATION_ENABLED=false`. UI checks sign in the owner
  account with an emailed code (`docs/testing/ui-checks.md`).
- Terraform provider: `trozz/pocketid ~> 2.4.2` (`terraform/providers.tf`).
- HTTP callbacks in Terraform: only `http://localhost:8085/auth/callback`
  (Argo CD CLI) and `http://127.0.0.1:34338/callback` (T3 relay). Both are
  loopback. Hermes and the others are HTTPS. T3 also uses `t3code://`.
- Admin API callers besides Terraform: `images/t3-relay/smoke.sh`
  (`/api/users`, `/api/user-groups`, `/api/users/<id>/one-time-access-token`)
  and `docs/testing/ui-checks.md` (`GET /api/users`,
  `POST /api/users/<id>/one-time-access-token`).
- Database: shared CNPG cluster `postgresql` in namespace `postgresql`,
  database `pocketid`. `ScheduledBackup` `postgresql-daily` backs up the
  whole cluster and needs `postgresql_backup_enabled` plus S3
  (`docs/agents/postgresql-backups.md`).
- Argo CD syncs the code repo at `argocd_code_revision` (default `HEAD`,
  auto-sync with self-heal). A deployment on `HEAD` picks up an image bump
  on merge.
- On 2026-12-21 the reused sandbox `homelab-sandbox` showed
  `platform-pocket-id` in `CrashLoopBackOff` on v2.15.0 (seen during the
  ADR-037 PoC; cause not recorded).

## Options

### A. Upgrade to v3.3.0 in one PR, with the provider switch

Image, env, provider, API callers, and docs change together. Provider 2.x
on v3 and 3.x on v2 are both outside upstream support, so they cannot ship
apart.

- Cost: one irreversible step per deployment; a coordinated Argo sync and
  Terraform apply.

### B. Stay on v2.15.0

- Cost: ADR-037 stays blocked; v2 gets no new features; Terraform keeps the
  archived Trozz provider.

### C. Move to the official Pocket ID Helm chart while upgrading

`oci://ghcr.io/pocket-id/charts/pocket-id` (chart version = app version).

- Cost: a chart swap and an irreversible app upgrade in the same step; new
  values layout, Service and labels. Two changes to debug at once. Can be a
  later ADR.

Rejected in ADR-006 and still rejected: Pocket ID in Terraform.

## Decision

**Option A**, pinned to `v3.3.0`. The three owner answers (2026-12-21)
are marked inline as owner answers 1–3.

**Workload** (`argocd/apps/pocket-id/values.yaml`)

- Image `ghcr.io/pocket-id/pocket-id`, tag
  `v3.3.0@sha256:61e663242502fd0db1207219b3837ac08e6cfa3b82c5391b22852a5fd758aa75`,
  the default distroless variant. Tag plus digest follows
  `argocd/apps/hermes-agent/values.yaml`.
- Add `FILE_BACKEND: database` (owner answer 2). Uploads move into the
  `pocketid` database and into its backups. No PVC. Files already lost on
  restarts do not come back; app logos are re-uploaded by hand if wanted.
- `/app/data`, `/app/cache` and `/tmp` stay on the writable container
  filesystem owned by 65532 in the image. No new volume, so no chown step.
- The upgrade tool is downloaded at first start. Its checksum is built
  into the image. A deployment without egress to GitHub mounts the `.gz`
  instead (rollout plan).
- No new Secret or ConfigMap. The Reloader annotations stay as they are.
  The database stays one URI in `pocket-id-db`; the rollout plan tells
  consumers it must be a `postgres://` or `postgresql://` URL.
- `ALLOW_INSECURE_CALLBACK_URLS` stays unset: every plain-HTTP callback is
  loopback.

**k3d SMTP ConfigMap** (`examples/complete/mailpit.tf`)

- Replace `EMAIL_ONE_TIME_ACCESS_AS_UNAUTHENTICATED_ENABLED` with
  `EMAIL_LOGIN_CODES=enabled`. Drop `EMAIL_LOGIN_NOTIFICATION_ENABLED`.
- Add `SMTP_ENABLED=true` (needed with `UI_CONFIG_DISABLED=true`) and
  `EMAIL_LOGIN_CODES_FOR_ADMINS=true`, so the UI checks can sign in the
  owner admin account by emailed code.

**Terraform**

- `terraform/providers.tf`: `pocket-id/pocketid ~> 3.1`. Every root module
  runs `terraform state replace-provider trozz/pocketid pocket-id/pocketid`
  once.
- Layer 3 resources, gates, and the seed group stay. ADR-037 removes
  Layer 3 later; dropping the seed-group `depends_on` now is churn.

**API callers**

- `images/t3-relay/smoke.sh` and `docs/testing/ui-checks.md` move to the
  `/api/admin/` paths. The smoke script reads `detail` from problem-JSON
  errors.

**Backup before the upgrade** (owner answer 1: both)

1. `pg_dump -Fc` of database `pocketid` from the CNPG primary, kept off the
   cluster. This is the normal rollback path; it touches no other app.
2. An on-demand CNPG `Backup` of cluster `postgresql`, if
   `postgresql_backup_enabled` is on. Restoring it rolls back every app, so
   it is the last resort only.

**Prod and other deployments** (owner answer 3)

1. Before merge, prod pins `argocd_code_revision` in `homelab-infra` to a
   commit or tag that still has v2.15.0. Merge then changes nothing in
   prod.
2. After merge, the owner takes both backups.
3. One `homelab-infra` change bumps the module source and
   `argocd_code_revision` together, after `state replace-provider`.
4. Pocket ID becomes v3 when Argo syncs. Layer 3 runs against v3 with
   provider 3.x. If the refresh with provider 3.x fails while Pocket ID is
   still v2, that apply runs with `-refresh=false`; the test plan settles
   whether that is needed.

Forks and other consumers get the same order in the rollout plan
(`docs/rollouts/ADR-055-pocket-id-v3-upgrade.md`, written in the
implementation PR).

**Rollback**

1. Pin `argocd_code_revision` back to the v2 revision. Scale
   `platform-pocket-id` to zero.
2. `pg_restore --clean` the `pocketid` dump.
3. Start v2.15.0. `terraform state replace-provider` back to
   `trozz/pocketid` with the old module ref.
4. Only if the dump fails: restore the CNPG `Backup` for the whole cluster.

**OIDC**: Pocket ID is the IdP. Clients, groups, callback URLs and client
ids do not change in this ADR. ADR-037 changes them later.

## Consequences

- Every login is down while the upgrade tool runs (`503`). Existing
  sessions may end and users sign in again (test plan gate).
- Each deployment needs one manual Terraform step (`replace-provider`) and
  a backup. Merge alone must not upgrade prod.
- Uploads survive restarts from now on, inside the `pocketid` database.
- A distroless pod has no shell. `kubectl exec` debugging needs the
  `-debian` tag or an ephemeral container.
- Admin API scripts use `/api/admin/`. Any private script on the old paths
  breaks.
- ADR-006's 401 race no longer applies on v3. The seed group stays until
  ADR-037.
- ADR-037 can start once this is live on the sandbox and prod.

## Test plan

On the reused k3d sandbox (`testing-app-changes`) for the migration, and on
a separate disposable k3d for a fresh install (ADR-037 owner answer 9).
Evidence redacts every secret and login code.

1. Sandbox Pocket ID is Healthy on v2.15.0 before the change. If it is
   still `CrashLoopBackOff`, find and fix the cause first, or stop.
2. Both backups exist. A `pg_restore --list` of the dump succeeds.
3. Sandbox upgrade: Argo sync to the branch; the pod logs the upgrade
   tool run and the good-start lines; Pocket ID is Healthy on v3.3.0;
   `FILE_BACKEND=database` is in effect (upload a logo, restart the pod,
   the logo stays).
4. `terraform state replace-provider`, then `terraform plan` from
   `examples/complete` shows **no** changes to `pocketid_client` /
   `pocketid_group`. Record whether a refresh with provider 3.x against
   v2.15.0 works (decides `-refresh=false`).
5. Browser login through Pocket ID for Argo CD and Coder with an emailed
   code from Mailpit for the owner admin account. Record whether old
   sessions survived.
6. Argo CD CLI login on `http://localhost:8085/auth/callback` and the T3
   relay smoke script on the new admin paths both pass.
7. Fresh install on a disposable k3d: `just provision` reaches Healthy
   Pocket ID v3.3.0 and Layer 3 creates all groups and clients.
8. Rollback rehearsal on the sandbox: steps 1–3 of Rollback bring back
   v2.15.0 with the same clients and groups. Then upgrade again.

Stop if Pocket ID, Argo CD SSO, or the sandbox Git revision is wrong. Do
not recreate the sandbox.
