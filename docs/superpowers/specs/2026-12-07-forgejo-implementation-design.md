# Forgejo implementation (ADR-043) — design

Date: 2026-12-07. Status: **implemented on k3d (PR feat/forgejo); open questions below await the owner**. The owner was not
available live: every question below was answered by the agent's
recommendation and is listed in "Open questions for the owner" (and in the
implementation PR) so the owner can overturn it. Implements
[ADR-043](../../decisions/ADR-043-forgejo-deploy.md) (merged in PR #110,
merge commit `7421364`) for issue #103. Plan:
[2026-12-07-forgejo-implementation.md](../plans/2026-12-07-forgejo-implementation.md).

## Intent

Run Forgejo on the k3d sandbox as ADR-043 decided, so that one repository
(`vymarkov/dotfiles`) can live on the homelab with GitHub as a push-mirror,
and prove that it can be backed up and restored before any prod overlay.
Prod stays off; turning prod on (and importing the real `dotfiles`) is a
later owner step.

## Goals

- Every object ADR-043 lists exists on k3d, owned by the layer the ADR names
  (Terraform: Tailscale Ingress, `forgejo-public` ConfigMap, Pocket ID client
  + group + `forgejo-oidc` Secret, Garage buckets + S3 Secrets; Argo: CNPG
  Database + role, SopsSecrets, the Forgejo chart, the backup CronJob).
- Login through Pocket ID: a member of `forgejo-users` gets an account on
  first login; a non-member is refused. Local registration is closed; one
  local admin exists as break-glass.
- Git over HTTPS works through the Tailscale host (clone, push, LFS), LFS
  objects and attachments land in Garage, not on the PVC.
- A push-mirror pushes on commit to a second remote.
- A `forgejo dump` archive reaches the backup bucket, and a restore from it
  brings the repository back (the backup gate, same spirit as ADR-041).

## Non-goals

- Prod enablement, R2 wiring on prod, the real `vymarkov/dotfiles` import and
  its GitHub mirror (owner steps; ADR OQ1).
- Migrating any other repository; Forgejo Actions and runners; Backstage;
  SSH transport (ADR OQ6 → HTTPS only); SMTP.
- A custom Forgejo image or a fork of the chart.

## What changed since ADR-043 was written

The ADR is the source of truth for **what**. These facts (checked
2026-12-07) change **how**; each is a deliberate deviation and is listed for
the owner.

| # | ADR text | Found | Resolution |
| --- | --- | --- | --- |
| R1 | Chart 17.3.2 / Forgejo 15.0.11 | Latest chart `17.3.3`, appVersion `15.0.12` (`helm show chart oci://code.forgejo.org/forgejo-helm/forgejo`, digest `sha256:420f4ece…c6eb8`) | Pin chart `17.3.3`; image tag + digest pinned in Task 0 of the plan |
| R2 | D6: one URI, how is OQ5 | Chart has no extra init containers, but `initPreScript` runs in `init-directories` before `init-app-ini`, and `config_environment.sh` loads every **symlink** under `/env-to-ini-mounts/additionals/` as an ini section named after the file | OQ5-A as designed below ("Database URI"): no chart fork, one URI key, split values only in a memory `emptyDir` and the generated `app.ini` |
| R3 | D7: OIDC `autoDiscoverUrl`; ADR-035 host per cluster | Not an app-template chart, so the ApplicationSet passes no `global.tsSuffix`; but `gitea.oauth` values end up inside a double-quoted bash argument in `configure_gitea.sh`, so `${VAR}` expands from the container env | Terraform ConfigMap `forgejo-public` carries `ROOT_URL`, `DOMAIN`, `OIDC_DISCOVERY_URL`; values reference them through env (`additionalConfigFromEnvs` for app.ini, `deployment.env` for the OIDC script). Same pattern as `vaultwarden-public` |
| R4 | D8: OIDC Secret keys `key`, `secret` | The chart reads `existingSecret` keys `key` and `secret` | `Secret/forgejo-oidc` keys `key`, `secret` (not `client_id` / `client_secret` as Vaultwarden) |
| R5 | D8: GitHub mirror token as a SopsSecret | A push-mirror is created through the Forgejo API/UI, which stores the token in its own database; the chart has no mirror setting | No mirror SopsSecret in v1. The owner creates the mirror once through the API with the token read by `read -rs` (runbook). Q-A below |
| R6 | D8: prod S3 keys from that cluster's tfvars | Prod is off and R2 is unproven (ADR OQ1) | v1 creates `forgejo-s3` / `forgejo-backup-s3` only when Garage is on (Vaultwarden pattern); without Garage the owner creates them. R2 wiring comes with prod enablement. Q-B below |
| R7 | D10: `forgejo_backup_enabled` TF flag gates the CronJob | The CronJob is an Argo object; a TF flag cannot add it to Argo values | `forgejo_backup_enabled` gates the backup bucket Secret; the CronJob is in `values-backup.yaml`, layered only by the k3d overlay (`valueFiles`). Both are needed for a running backup, as `forgejo_enabled` + overlay are for the app |
| R8 | "Database CR + role" | Roles live in the shared `argocd/platform/cnpg-cluster/values.yaml` (prod too) | `app-forgejo-database` enabled in the **base** features (like `app-vaultwarden-database`), so the role's password Secret exists wherever the role does. Cost: empty DB + role on prod. Q-C below |

## Approaches

1. **Official Forgejo chart through Argo (multi-source), Terraform for the
   per-cluster pieces** — chosen. Uses the chart's own init logic (env→ini,
   admin user, OAuth source sync, PVC). Cost: no `global.tsSuffix`, so host
   values come from a TF ConfigMap through env (R3); the DB URI needs the
   `initPreScript` bridge (R2).
2. **bjw-s app-template with the Forgejo image** (as OTS / Vaultwarden):
   uniform with the rest of `platform-apps`, gets `global.tsSuffix`. Cost: we
   re-implement what the chart does (app.ini generation, secret keys on first
   start, admin creation, OAuth source add/update) in our own scripts, and
   own them through every Forgejo upgrade. Rejected: more custom code.
3. **Terraform `helm_release`**: rejected by ADR-043 Options §2 (day-2 apps
   are Argo's, ADR-002/003).

## Architecture

```text
Pocket ID (ns pocket-id) ── OIDC discovery over MagicDNS HTTPS
        ▲  OIDC_DISCOVERY_URL (ConfigMap forgejo-public, TF)
Tailscale Ingress forgejo (TF) ──► Service forgejo-http:3000 ──► Deployment forgejo (1 replica, Recreate)
  host forgejo${ts_suffix}                                         │ init-directories: initPreScript splits DATABASE_URL
                                                                   │ init-app-ini: env + ini fragments → /data/gitea/conf/app.ini
                                                                   │ configure-gitea: migrate, admin user, OAuth source "pocket-id"
                                                                   ├─► PVC forgejo-data (RWO, 10Gi) at /data  (repos, app.ini)
                                                                   ├─► CNPG postgresql-rw.postgresql:5432/forgejo (URI only in Secret forgejo-db)
                                                                   └─► Garage bucket forgejo-k3d-data (LFS, attachments, avatars, packages)
CronJob forgejo-backup (podAffinity → same node) : forgejo dump ──► Garage bucket forgejo-k3d-backup
```

### Object ownership

| Object | Namespace | Owner | Gate |
| --- | --- | --- | --- |
| ConfigMap `forgejo-public` (`ROOT_URL`, `DOMAIN`, `OIDC_DISCOVERY_URL`) | platform-apps | TF `terraform/forgejo.tf` | `argocd_enabled && forgejo_enabled` |
| Ingress `forgejo` (class `tailscale`, Homepage annotations) | platform-apps | TF | `… && tailscale_operator_enabled` |
| `pocketid_group.forgejo_users`, `pocketid_client.forgejo` (confidential; `pkce_enabled` only if Forgejo 15 sends PKCE — Task 0; `allowed_user_groups`, callback `${ROOT_URL}user/oauth2/pocket-id/callback`) | — | TF `terraform/pocketid-oidc.tf` | `pocketid_oidc_enabled && forgejo_enabled`; group `depends_on` `pocketid_group.immich_users` |
| Secret `forgejo-oidc` (`key`, `secret`) | platform-apps | TF (exception, as `vaultwarden-oidc`) | same `&& argocd_enabled` |
| Secret `forgejo-s3` (`MINIO_*` for app.ini `[storage]`) | platform-apps | TF (exception, as `verdaccio-s3`) | `argocd_enabled && forgejo_enabled && object_storage_enabled` |
| Secret `forgejo-backup-s3` (`AWS_*`, `BUCKET`) | platform-apps | TF (exception, as `vaultwarden-backup-s3`) | `… && forgejo_backup_enabled` |
| Garage buckets `forgejo-k3d-data`, `forgejo-k3d-backup` | garage | TF `object_storage_buckets` (examples/complete default list) | Garage on |
| NetworkPolicy `forgejo-allow-ingress` (from `tailscale-system`, port 3000) | platform-apps | TF `network-policies.tf` | `network_policies_enabled && forgejo_enabled` (existing gate shape) |
| `Database` `forgejo` + SopsSecret `postgresql-forgejo-role` | postgresql | Argo `app-forgejo-database` (`argocd/forgejo/`) | base features row (R8) |
| Role `forgejo` in `cluster.roles` | postgresql | Argo `platform-cnpg-cluster-helm` | always (R8) |
| SopsSecrets `forgejo-db` (`DATABASE_URL`), `forgejo-admin` (`username`, `password`) | platform-apps | Argo `app-forgejo` via `secretsPath: argocd/apps/forgejo/secrets` | features row |
| Deployment, Services, PVC, init Secrets, backup CronJob | platform-apps | Argo `app-forgejo` (chart `forgejo` 17.3.3, release `app-forgejo`, `fullnameOverride: forgejo`) | base off, k3d overlay on |

The Argo row: `sourceKind: helm`, `chartRepo: code.forgejo.org/forgejo-helm`
(no `oci://`, as the ARC rows), `chart: forgejo`, `chartVersion: "17.3.3"`,
`valuesPath: argocd/apps/forgejo`, `valueFile: values.yaml`,
`secretsPath: argocd/apps/forgejo/secrets`, `namespace: platform-apps`,
`createNamespace: "false"`, `wave: "10"`. k3d overlay:
`valueFiles: [values-k3d.yaml, values-backup.yaml]`. `values-k3d.yaml` sets
`migrations.ALLOW_LOCALNETWORKS: true`, which the k3d push-mirror test needs (the mirror target is a
second repo on the same Forgejo, a private in-cluster address); prod never layers it.

### Workload contract (chart values)

- `fullnameOverride: forgejo`; `image.rootless: true`; image tag + digest
  pinned (plan Task 0); `strategy.type: Recreate`; `replicaCount: 1`.
- `deployment.annotations`:
  `secret.reloader.stakater.com/reload: "forgejo-db,forgejo-admin,forgejo-oidc,forgejo-s3"`,
  `configmap.reloader.stakater.com/reload: "forgejo-public"`. Nothing else
  is read; the chart's own `forgejo-init` / `forgejo-inline-config` Secrets
  change with the release and roll the pod through the chart's
  `checksum/config` annotation.
- `deployment.env` (all containers incl. init): `DATABASE_URL` from
  `forgejo-db`; `OIDC_DISCOVERY_URL` from `forgejo-public`.
- `gitea.additionalConfigFromEnvs` (init-app-ini only):
  `FORGEJO__SERVER__ROOT_URL`, `FORGEJO__SERVER__DOMAIN` from
  `forgejo-public`; `FORGEJO__STORAGE__MINIO_*` from `forgejo-s3`.
- `gitea.config`: `server` (`DISABLE_SSH: true`, `START_SSH_SERVER: false`,
  `LFS_START_SERVER: true`, `OFFLINE_MODE: true`); `database.DB_TYPE:
  postgres` (nothing else: R2); `storage.STORAGE_TYPE: minio`,
  `MINIO_USE_SSL: false`, `MINIO_BUCKET_LOOKUP_TYPE: path` (Garage);
  `service` (`DISABLE_REGISTRATION: false`,
  `ALLOW_ONLY_EXTERNAL_REGISTRATION: true`, `SHOW_REGISTRATION_BUTTON:
  false`, `REQUIRE_SIGNIN_VIEW: true`); `oauth2_client`
  (`ENABLE_AUTO_REGISTRATION: true`, `ACCOUNT_LINKING: login`, `USERNAME`
  per the Forgejo 15 cheat sheet, checked in Task 0); `session.COOKIE_SECURE:
  true`; `security.INSTALL_LOCK: true`; `cache`/`queue`/`session` stay on
  the chart defaults (no Redis / Valkey in v1).
- `gitea.admin`: `existingSecret: forgejo-admin`, `email` a literal
  non-personal address, `passwordMode: keepUpdated`.
- `gitea.oauth`: one entry `name: pocket-id`, `provider: openidConnect`,
  `existingSecret: forgejo-oidc`,
  `autoDiscoverUrl: "${OIDC_DISCOVERY_URL}"` (R3), `scopes: "openid profile
  email"`.
- `persistence`: `claimName: forgejo-data`, `size: 10Gi`, storage class from
  the cluster default (ADR OQ3), annotations `helm.sh/resource-policy: keep`
  **and** `argocd.argoproj.io/sync-options: Delete=false,Prune=false` (Argo
  ignores the Helm annotation; Vaultwarden lesson).
- `ingress.enabled: false` (Terraform owns it); `service.ssh` left at
  ClusterIP (unused).
- Resources: requests `cpu 100m / memory 256Mi`, limits `cpu 1 / memory
  1Gi`; init containers small requests.
- `serviceAccount.automountServiceAccountToken: false` (chart default).

### Database URI (R2, ADR OQ5-A)

`initPreScript` (bash, `set -euo pipefail` from the chart) parses
`$DATABASE_URL` (`postgres[ql]://user:pass@host[:port]/db[?sslmode=…]`) with
one regex, percent-decodes user and password, and writes an ini fragment to
a memory `emptyDir` mounted at `/env-to-ini-mounts/additionals/zz-db/` in
both init containers (`extraInitVolumeMounts`):

```text
/env-to-ini-mounts/additionals/zz-db/.d/database   (HOST=host:port, NAME, USER, PASSWD, SSL_MODE)
/env-to-ini-mounts/additionals/zz-db/database -> .d/database   (symlink: the loader only reads links)
```

`init-app-ini` then folds it into `app.ini` like any `additionalConfigSources`
entry. The script fails the pod start on an unparsable URI and never echoes
values (`set -x` in the chart script starts **after** `initPreScript`). The
split values exist only in that `emptyDir` (memory, pod lifetime) and in
`app.ini` on the PVC, where Forgejo keeps its DB password in every install
anyway. Changing the one URI key changes the database at the next roll
(Reloader).

## Backup and restore design

1. **Archive.** CronJob `forgejo-backup` (daily `45 3 * * *`, plus manual
   `kubectl create job --from=cronjob/forgejo-backup`), rendered by the
   chart's `extraDeploy` in `values-backup.yaml`. Pod affinity to the Forgejo
   pod (RWO). Init container (Forgejo image, user 1000, PVC mounted
   read-only, `DATABASE_URL`-free: it uses the generated
   `/data/gitea/conf/app.ini`):
   `forgejo dump -c /data/gitea/conf/app.ini --work-path /data --tempdir /work --database postgres --type tar.gz --file /work/forgejo-<UTC>.tar.gz`
   then a `.sha256`. Upload container: the `amazon/aws-cli` pin already used
   by Vaultwarden, path-style config, `s3://$BUCKET/dump/…`, keep the newest
   14. `envFrom: forgejo-backup-s3`.
2. **S3 objects (ADR OQ2).** The first k3d run checks whether the archive
   contains the LFS object and the attachment (`tar -tzf | grep -E
   '^(lfs|attachments)/'`). If yes: done. If no: the upload container also
   runs `aws s3 sync` of the data bucket into `s3://$BUCKET/objects/` (the
   backup Secret then also gets read access to the data bucket — same Garage
   key on k3d).
3. **Database.** The dump carries Forgejo's own SQL export; CNPG barman
   backups (working on k3d per the Vaultwarden OQ4 finding) stay the primary
   DB recovery path.
4. **Restore drill (gate)**, documented in `docs/runbooks/forgejo.md`:
   seed (test repo with 2 commits, one LFS file, one issue with an
   attachment; record HEAD sha, LFS oid, attachment sha256, row counts of
   `repository`, `issue`, `attachment`, `lfs_meta_object`); back up; make an
   "after backup" commit; damage (scale to 0, drop and recreate DB `forgejo`
   owned by `forgejo`, empty the PVC, and empty the data bucket if the dump
   holds the objects); restore (Job: download + sha256 check, unpack repos
   and `data/` into the PVC, `psql` the dump's SQL into `forgejo`, restore
   objects); scale to 1. Pass when HEAD sha, LFS oid, attachment hash and row
   counts equal the seed record, the "after backup" commit is absent, and SSO
   login still works.

## Push-mirror

v1 proves the mechanism without GitHub credentials: on k3d the test repo
gets a push-mirror to a **second test repo on the same Forgejo** (HTTP URL of
the in-cluster Service, credentials of a test user), `sync_on_commit: true`;
a push to the first repo shows up in the second. The GitHub mirror of the
real `vymarkov/dotfiles` (fine-grained token, Contents write on that repo
only; Forgejo force-pushes) is an owner runbook step at prod enablement (R5).

## Test plan (maps to ADR-043 "Test plan")

| ADR row | Proof |
| --- | --- |
| Argo Synced/Healthy, Reloader | `app-forgejo`, `app-forgejo-database` on the branch revision; pod Ready; Deployment annotations list exactly the Secrets/ConfigMap above; change a value in `forgejo-public` → pod rolls (`last-reloaded-from`) |
| UI over Tailscale | `https://forgejo-<env>.<tailnet>` → 200, login page shows the "pocket-id" button and no register link |
| SSO | member of `forgejo-users` logs in (Mailpit OTP, `docs/testing/ui-checks.md`) and gets an account; non-member refused by Pocket ID |
| HTTPS push + LFS + attachment | clone/push over the Tailscale host with an access token; LFS object and attachment present in `forgejo-k3d-data` (`aws s3 ls`), absent from the PVC |
| Push-mirror | second repo receives the pushed commit (R5 scope) |
| Backup | CronJob Job completes; archive + `.sha256` in `forgejo-k3d-backup`; OQ2 answered |
| Restore drill | section above |
| DB URI | `forgejo-db` has one key; `app.ini` `[database]` populated; no host/user in Git or values |
| Static | `helm template` of chart 17.3.3 with the values, kubeconform; every `scripts/check-*.sh` / `test-*.sh`; `check-terraform-module.sh` |

## Open questions for the owner

Recorded, not asked live (owner unavailable); the agent proceeds with the
recommendation. ADR-043 OQ1–OQ7 are taken as their recommendations (A,
except OQ1 which stays open: prod is off).

| # | Question | Options | Chosen (why) |
| --- | --- | --- | --- |
| ADR OQ2 | `forgejo dump` vs S3 objects | A verify on k3d, add bucket sync if missing; B accept no object backup | A (cheap to test). **Result:** the dump includes the S3 objects; no sync. Also found: its SQL cannot be replayed with psql, so the backup adds `pg_dump` (runbook) |
| ADR OQ4 | Backup on k3d | A literal `forgejo_backup_enabled = true` + overlay `values-backup.yaml`; B off | A (untested backup is not a backup) |
| ADR OQ5 | DB URI with split-only settings | A `initPreScript` bridge; B split-key exception | A (rule holds, no chart fork) |
| ADR OQ6 | Git transport | A HTTPS only; B SSH via Tailscale LB | A |
| ADR OQ7 | Accounts | A OIDC auto-registration + local admin break-glass; B OIDC only | A |
| Q-A | GitHub mirror token (R5) | A owner creates the mirror once via API, token only in Forgejo DB; B optional SopsSecret + PostSync Job that creates the mirror | A (one place to rotate; no automation for a one-off) |
| Q-B | Prod S3 Secrets (R6) | A v1 Garage only, R2 wiring at prod enablement; B add R2 vars now | A (prod off, R2 unproven) |
| Q-C | `app-forgejo-database` in the base (R8) | A base-enabled, empty DB + role on prod; B k3d-only row and role | A (same as Vaultwarden OQ5; no role without its Secret) |
| Q-D | New Tailscale host `forgejo-<env>` on the sandbox (one Let's Encrypt cert) | A approve one host; B port-forward only | A (SSO needs the HTTPS callback) |
| Q-E | Pocket ID test users | A agent creates a member and a non-member on k3d via the admin API, deletes them after; B owner creates them | A (Vaultwarden OQ6 precedent) |
| Q-F | Admin e-mail | A literal `forgejo-admin@localhost.invalid`; B owner's address | A (no personal data in Git) |

## Left to the builder

Exact Forgejo image digest; whether the Forgejo 15 OIDC client sends PKCE (undocumented: `pkce_enabled = false` is safe either way, builder
chose it); `USERNAME` / `ACCOUNT_LINKING` stay at the defaults (goth maps `preferred_username` to the nickname);
`MINIO_BUCKET_LOOKUP_TYPE` is not set (not verified for 15; Garage path-style is the client default); restore Job manifest details; Homepage
tile group/icon.
