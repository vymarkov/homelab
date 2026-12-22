# ADR-055: Upgrade Pocket ID from v2.15.0 to v3

- Status: Accepted (owner, 2026-12-22)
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

### Findings (checked 2026-12-21, review facts 2026-12-22)

**Upstream**

- Latest release: **v3.3.0**. Image `ghcr.io/pocket-id/pocket-id:v3.3.0`
  exists (index digest
  `sha256:61e663242502fd0db1207219b3837ac08e6cfa3b82c5391b22852a5fd758aa75`,
  amd64, arm64, arm/v7; the upgrade tool ships only amd64 and arm64). The
  default v3 image is distroless (UID/GID 65532, no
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
  The amd64 `.gz` is about 9.75 MB, too big for a ConfigMap.
- `/healthz` answers `503` until startup and the upgrade finish, then
  `204` (`backend/internal/bootstrap/router_bootstrap.go` at v3.3.0).
- The upgrade tool skips the migration when `goose_db_version` exists
  (`internal/tov3/upgrade.go` in `pocket-id/upgrade` v3.12.0), so a
  half-restored database is not upgraded again.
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
  In code the static key gets every instance-wide admin scope, including
  `admin-access:write` (`backend/internal/middleware/authenticator.go`,
  `backend/internal/authz/scope.go` at v3.3.0).
- Sign-in contracts used by this repo's scripts: the one-time-access token
  exchange takes `{"token":…}` in a JSON body, not the URL; device-flow
  verify keeps `?code=` but needs a JSON body; the login-code mail subject
  is `Your {appName} login code`; the email field is `id="email"`
  (v3.3.0 `onetimeaccess/module.go`, `oidc/device_handler.go`,
  `resources/i18n/email/en.json`, `routes/login/alternative/email`).
- Terraform: official provider `pocket-id/pocketid` 3.x "works with Pocket
  ID v3. Keep using provider 2.x with Pocket ID v2." Migration from
  `trozz/pocketid` is `terraform state replace-provider trozz/pocketid
  pocket-id/pocketid`; resource names stay `pocketid_client` /
  `pocketid_group`
  ([provider README](https://github.com/pocket-id/terraform-provider-pocketid)).
  Latest 3.1.0 (2026-12-16). Provider 3.1.0 reads `/api/admin/clients` and
  `/api/admin/user-groups`; v2.15.0 answers `404`, so a 3.x refresh against
  v2 fails. Provider 2.4.2 against v3 fails the same way. Verified by both
  reviewers on 2026-12-22 (source at the tags, plus a mock API run).
- Edition: self-hosted open source; Pocket ID is BSD-2-Clause, the provider
  MIT. No paid tier.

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
- HTTP callbacks in Terraform today: only `http://localhost:8085/auth/callback`
  (Argo CD CLI) and `http://127.0.0.1:34338/callback` (T3 relay). Both are
  loopback. Hermes, LiteLLM (`${local.litellm_url}/sso/callback`, ADR-047) and
  the others are HTTPS. T3 also uses `t3code://`.
  The Immich client left Terraform state with `destroy = false`
  (`terraform/pocketid-oidc.tf`) and stays live; its old default callbacks
  were `http://<LAN-IP>:30041/…`. Live prod callbacks are unknown here.
- API and sign-in callers besides Terraform: `images/t3-relay/smoke.sh`
  (`/api/users`, `/api/user-groups`, `/api/users/<id>/one-time-access-token`,
  `POST /api/one-time-access-token/<token>`, device verify);
  `examples/complete/justfile` `mailpit-otp` (subject exactly `Login Code`);
  `docs/testing/ui-checks.md` (`GET /api/users`, `input#Email`).
- No probes on the Pocket ID container (render of `app-template` 4.6.2).
- Database: shared CNPG cluster `postgresql` in namespace `postgresql`,
  database `pocketid`. `ScheduledBackup` `postgresql-daily` backs up the
  whole cluster and needs `postgresql_backup_enabled` plus S3
  (`docs/agents/postgresql-backups.md`). Base values set
  `backups.enabled: false` (`argocd/platform/cnpg-cluster/values.yaml`),
  and the template `argocd/postgresql/backup.yaml` names a cluster
  `postgresql-cluster` that does not exist. The `pocketid` database is a
  CNPG `Database` CR (`ensure: present`, owner `pocketid`); CNPG does not
  recreate a dropped database while the CR generation is unchanged.
- Argo CD syncs the code repo at `argocd_code_revision` (default `HEAD`,
  auto-sync with self-heal). A deployment on `HEAD` picks up an image bump
  on merge.
- Sandbox `homelab-sandbox` (checked 2026-12-22, read-only):
  `platform-pocket-id` is in `CrashLoopBackOff` on v2.15.0 (693 restarts in
  2d10h). Log: `failed to create JWT service: error loading signing key:
  failed to load key: failed to decrypt key: failed to decrypt data`. The
  `pocketid` database dates from 2026-12-10, and its `kv` rows
  `jwt_private_key.json` and `session_key.json` are encrypted with the key
  of that time. Secret `pocket-id-encryption` was recreated by its
  ExternalSecret on 2026-12-19 23:19, at the ADR-052 ESO cutover, with a
  different `ENCRYPTION_KEY`; the pod has crashed since. ADR-052 D4 copies
  prod's encrypted files as is, so prod should keep its key; a healthy v2
  pod proves the key matches.
- On 2026-12-22 the host k3d `homelab-sandbox` (env 105) turned out to be an
  orphan (its tailnet names belong to DevPod `homelab-sandbox-105`). Its
  `pocketid` database was reset with the owner's approval, and Layer 3
  recreates clients and groups there. The working sandbox for the
  implementation is `homelab-sandbox-103`: `vymarkov/homelab` master, ESO in
  place, Pocket ID healthy on v2.15.0.

### Experiment (2026-12-22, disposable Docker)

Postgres 17 plus Pocket ID v2.15.0, then v3.3.0 at the pinned digest,
`ANALYTICS_DISABLED=true`, same `ENCRYPTION_KEY` and `STATIC_API_KEY`. A
minimal Terraform root with the same resource shapes as
`terraform/pocketid-oidc.tf` and `terraform/t3-relay.tf` (seed group, three
groups, confidential clients with and without PKCE, the Argo CD loopback
callback, public client `t3-code`). The containers, keys, dump and state
were deleted afterwards. No values are recorded.

1. Provider 2.4.2 on v2: apply creates 8 resources; the next plan is empty.
2. A test user in `t3-relay-users` got a Pocket ID session cookie and, by
   device flow with `offline_access`, a refresh token for `t3-code`.
3. `pg_dump -Fc` with owners, then v3.3.0: the log shows `Upgrading to
   Pocket ID v3` / `Upgraded to Pocket ID v3`; `/healthz` = `204` in about
   4 s on this tiny database.
4. Sessions after the upgrade:
   - the old Pocket ID session cookie: `401` (users sign in to Pocket ID
     again);
   - the old refresh token: `200` (apps that refresh keep their login);
   - the JWKS `kid` is unchanged (ID tokens issued on v2 still verify).
5. Provider 2.4.2 against v3: plan fails, `Error reading user group …
   HTTP 404`.
6. Apply 2: `state replace-provider` (8 resources), `init -upgrade` (installs
   `pocket-id/pocketid` v3.1.0), full plan with refresh: **No changes**. The
   client secret in state is unchanged.
7. Rollback: v3 stopped; `DROP DATABASE … WITH (FORCE)`, `CREATE DATABASE …
   OWNER pocketid`, `pg_restore --exit-on-error --single-transaction`:
   exit 0, `goose_db_version` gone, `schema_migrations` back, user / client
   / group counts equal. v2 first exited with `already one instance of
   Pocket ID running` (the dump was taken from a running v2), then started
   on the next try about 10 s later. State back to `trozz/pocketid` with the
   old lockfile: full plan **No changes**, secret unchanged.
8. A second upgrade to v3.3.0 after that rollback succeeded.

Not covered: the full `terraform/` module (only the `pocketid_*` resources
were mirrored; other resources do not use this provider), Argo CD
self-heal timing, and browser flows.

## Options

### A. Upgrade to v3.3.0 in one PR, with the provider switch

Image, env, provider, API callers, and docs change together. Provider 2.x
on v3 and 3.x on v2 are both outside upstream support, so they cannot ship
apart.

- Cost: one irreversible step per deployment; a backup set and two
  Terraform applies around one Argo sync.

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
are marked inline as owner answers 1–3. The 2026-12-22 review changed
how answer 3 is carried out (two Terraform applies, not one); the answer
itself (pin before merge, bump after backups) stands.

**Workload** (`argocd/apps/pocket-id/values.yaml`)

- Image `ghcr.io/pocket-id/pocket-id`, tag
  `v3.3.0@sha256:61e663242502fd0db1207219b3837ac08e6cfa3b82c5391b22852a5fd758aa75`,
  the default distroless variant. Tag plus digest follows
  `argocd/apps/hermes-agent/values.yaml`. Migration is supported on amd64
  and arm64 only.
- Add `FILE_BACKEND: database` (owner answer 2). Uploads move into the
  `pocketid` database and into its backups. No PVC. Files on the v2
  container filesystem are lost at the switch, as on any v2 restart today;
  app logos are re-uploaded by hand if wanted.
- Add a **readiness** probe `httpGet /healthz` on port 1411. No liveness
  probe: it could kill the pod during the one-time migration. Layer 3 and
  OIDC consumers wait for `204`, not for pod `Running`.
- `/app/data` and `/app/cache` are owned by 65532 in the image and `/tmp`
  is mode 1777, all on the writable container filesystem. No new volume,
  so no chown step.
- The upgrade tool is downloaded at first start from GitHub (release
  assets); its checksum is built into the image. A deployment without that
  egress delivers the original `.gz` through an initContainer and an
  `emptyDir` mounted at `/app/` (rollout plan). A ConfigMap cannot hold it.
- No new Secret or ConfigMap. Reloader already lists the five objects the
  rendered workload reads (`pocket-id-db`, `pocket-id-encryption`,
  `pocket-id-static-api`, `pocket-id-public`, `pocket-id-smtp`) and watches
  `pocket-id`. The database stays one URI in `pocket-id-db`
  (`DB_CONNECTION_STRING`).
- Network path is unchanged: Tailscale Ingress terminates HTTPS and sends
  HTTP to ClusterIP `platform-pocket-id:1411`; the issuer stays the HTTPS
  `APP_URL`.
- `ALLOW_INSECURE_CALLBACK_URLS` stays unset. It is global to the IdP, so
  it needs an owner exception, not a default.

**k3d SMTP ConfigMap** (`examples/complete/mailpit.tf`)

- Replace `EMAIL_ONE_TIME_ACCESS_AS_UNAUTHENTICATED_ENABLED` with
  `EMAIL_LOGIN_CODES=enabled`.
- Keep `EMAIL_LOGIN_NOTIFICATION_ENABLED` for the first v3 start, as the
  upstream guide asks; a follow-up commit removes it after the sandbox
  upgrade.
- Add `SMTP_ENABLED=true` (needed with `UI_CONFIG_DISABLED=true`) and
  `EMAIL_LOGIN_CODES_FOR_ADMINS=true`, so the UI checks can sign in the
  owner admin account by emailed code.

**Terraform**

- `terraform/providers.tf`: `pocket-id/pocketid ~> 3.1`. Update the four
  `.terraform.lock.hcl` files and check their diff (`init -upgrade` can
  move other providers too). Update `.env.example` and
  `docs/oidc-pocket-id.md`; add a pointer to ADR-055 in ADR-006 and
  ADR-023.
- Every root module runs `terraform state replace-provider trozz/pocketid
  pocket-id/pocketid` once, in the order below.
- Layer 3 resources, gates and the seed group stay. ADR-037 removes
  Layer 3 later; dropping the seed-group `depends_on` now is churn. Master's
  LiteLLM client (ADR-047: group `litellm-admins`, client `litellm`, HTTPS
  callback) uses the same `pocketid_client` / `pocketid_group` resources and
  is covered by the provider switch, the callback inventory and the apply 2
  no-change gate.
- The static key keeps every admin scope. It stays the ADR-006 exception
  (Terraform-seeded `pocket-id-static-api`); rotation stays as today:
  change `POCKETID_API_TOKEN`, apply, Reloader restarts Pocket ID.

**API and sign-in callers**

- `images/t3-relay/smoke.sh`: admin calls and cleanup move to
  `/api/admin/…`; the one-time token goes in a JSON body
  `{"token":…}`; device verify sends a JSON body (`{}`). Keep the existing
  `iss` / `aud` checks.
- `examples/complete/justfile` `mailpit-otp`: match the v3 subject
  (`Your {appName} login code`) and keep the recipient, freshness and
  `/lc/` checks.
- `docs/testing/ui-checks.md`: `/api/admin/` paths; find the email field
  by its label or `id="email"`.

**Backup before the upgrade** (owner answer 1: both; both are required)

1. Pre-flight, without printing values: `DB_CONNECTION_STRING` starts with
   `postgres://` or `postgresql://` and names database `pocketid`. Pocket
   ID is healthy on v2.15.0, which proves `ENCRYPTION_KEY` still decrypts
   the stored keys (the sandbox shows what a mismatch looks like).
2. `pg_dump -Fc` of `pocketid` from the CNPG primary, **with** owners (no
   `--no-owner`). Encrypt it with age to the owner's key and keep it off
   the cluster until the owner closes the rollback window. Prove it
   restores: `pg_restore` into a scratch database, then drop that database.
   `pg_restore --list` alone does not prove a restore.
3. An on-demand CNPG `Backup` with `cluster.name: postgresql` and a unique
   name. Prod has backups off by default, so the owner first enables S3
   and WAL archiving. No `phase: completed` → no upgrade. Record the backup
   name and recovery point. The implementation PR fixes the cluster name in
   `argocd/postgresql/backup.yaml`.
4. `terraform state pull`, encrypted the same way, plus the old lockfile.
5. Inventory the callbacks of **every** live Pocket ID client, including
   ones outside Terraform (Immich). A non-loopback `http://` callback
   blocks the upgrade until that app moves to HTTPS or the owner grants an
   `ALLOW_INSECURE_CALLBACK_URLS` exception.

**Prod and other deployments** (owner answer 3)

1. Before merge, prod pins `argocd_code_revision` in `homelab-infra` to the
   `master` commit just before the merge (v2.15.0). Merge changes nothing
   in prod.
2. Take every item in "Backup before the upgrade". Stop other Terraform
   runs on that state until step 5.
3. **Apply 1**, old module source and provider 2.4.2, full refresh against
   v2: change only `argocd_code_revision` to the merged revision. The plan
   must be exactly the `argocd_root` change; apply that saved plan.
4. Wait for v3: `/healthz` = `204`, the log shows the upgrade finished,
   OIDC discovery answers. No Terraform run in between: provider 2.4.2
   fails against v3.
5. **Apply 2**: bump the module source, `state replace-provider`,
   `init -upgrade`, then a full plan with refresh. Any create, delete,
   replace, or change in `pocketid_*` (ids, groups, secrets) stops the
   rollout. Apply.

`-refresh=false` and `-target` are not used: apply 1 runs while v2 is
still up, and `argocd_root` depends on `helm_release.argocd`, which reads
`pocketid_client.argocd`. Forks and other consumers get the same order in
the rollout plan (`docs/rollouts/ADR-055-pocket-id-v3-upgrade.md`, committed
in the implementation PR with a Rollout plan section in its description;
`writing-an-adr` step 5, gated since PR #6).

**Rollback**

1. With Argo running, pin `argocd_code_revision` back to the v2 revision
   (old module, provider 2.4.2; the plan is only `argocd_root`; use
   `-refresh=false` only if the IdP is down). Wait until the Deployment
   shows `v2.15.0`. v2 failing on the v3 database is expected and writes
   nothing.
2. Pause Argo (scale `argocd-application-controller` to 0 and wait for its
   pod to go, as in `docs/runbooks/forgejo.md`), then scale
   `platform-pocket-id` to 0. Do not touch the `Database` CR.
3. On the CNPG primary, as `postgres`:
   `DROP DATABASE pocketid WITH (FORCE)`, `CREATE DATABASE pocketid OWNER
   pocketid`, then `pg_restore --exit-on-error --single-transaction` of the
   dump. `pg_restore --clean` over the v3 database is not used: it leaves
   v3 tables and `goose_db_version`, and a later upgrade then skips the
   migration.
4. Check before start: `schema_migrations` exists, `goose_db_version` does
   not, and the user, client and group counts match the pre-upgrade
   record.
5. Scale the Argo controller back to 1. Check health, login, clients and
   groups.
6. If apply 2 already ran: old module source and lockfile, `state
   replace-provider` back to `trozz/pocketid`, full plan with no changes.
   Push the saved state copy only as a last resort; it also rolls back
   every other resource.
7. Only if the dump cannot be restored: the CNPG `Backup` of the whole
   cluster, which rolls back every app's data to its recovery point.

**OIDC**: Pocket ID is the IdP. Clients, groups, callback URLs and client
ids do not change in this ADR. ADR-037 changes them later.

## Consequences

- Every login is down while the upgrade tool runs (`503`). Pocket ID's own
  browser sessions end: each user signs in to Pocket ID again. Refresh
  tokens and the signing key survive, so apps that refresh keep their
  sessions (experiment, step 4).
- Each deployment needs a backup set, two Terraform applies with a wait
  between them, and one `replace-provider`. Merge alone must not upgrade
  prod.
- The prod pin freezes **every** app on the shared code revision until
  apply 1, and a rollback pin reverts the manifests of every app on that
  revision. Data rollback covers only `pocketid`, unless the CNPG `Backup`
  is used.
- Pocket ID v3 moves fast (v3.0.0 on 2026-12-10, v3.3.0 on 2026-12-20).
  Later bumps inside v3 need their own release-note read.
- DR from a v2-era backup runs the upgrade again on first start, so it
  needs GitHub egress or the offline `.gz`.
- Uploads survive restarts from now on, inside the `pocketid` database.
- A distroless pod has no shell. Debugging needs the `-debian` tag or an
  ephemeral container. After an unclean v2 stop, the first v3 start can
  exit with `already one instance … running` until the old lock clears;
  check that the old pod is gone before calling it a failure.
- Admin API scripts use `/api/admin/`. Any private script on the old paths
  breaks.
- ADR-006's 401 race no longer applies on v3. The seed group stays until
  ADR-037.
- ADR-037 can start once this is live on the sandbox and prod.

## Test plan

Two clusters, as ADR-037 owner answer 9 set:

- **Migration** on the reused sandbox `homelab-sandbox`
  (`testing-app-changes`): branch override through `argocd_code_revision`.
- **Fresh install** on a separate disposable k3d with its own kube context,
  Terraform state directory and `.env`, and `argocd_code_revision` set to
  the branch SHA (the wrapper otherwise syncs `master`). T3 relay is turned
  on explicitly there. The disposable cluster is deleted afterwards.

Evidence names the synced SHA and redacts every secret and login code.

1. Sandbox Pocket ID is Healthy on v2.15.0 before the change. On the
   working sandbox `homelab-sandbox-103` it is. The crashed host k3d
   `homelab-sandbox` was an orphan; its `pocketid` database was reset with
   the owner's approval on 2026-12-22 (Findings).
2. Backup set: URI pre-flight passes; the dump restores into a scratch
   database; the CNPG `Backup` reaches `completed` (or, on k3d without S3,
   record that this step was skipped and why); callback inventory has no
   non-loopback `http://`.
3. Apply 1 plan is only `argocd_root`. After sync, the pod logs the upgrade
   and `/healthz` returns `204`; readiness was false while it answered
   `503`. `FILE_BACKEND=database` works: upload a logo, restart the pod, the
   logo stays.
4. Apply 2: `replace-provider`, `init -upgrade`, full plan shows no change
   to any `pocketid_*` on the full `examples/complete` module (the
   experiment proved it for the `pocketid_*` resources only).
5. Browser login through Pocket ID for Argo CD, Coder and LiteLLM with an
   emailed code from Mailpit for the owner admin account; a user outside the
   allowed group is refused. An Argo CD session opened before the upgrade
   is still valid after it.
6. Argo CD CLI login on `http://localhost:8085/auth/callback`; the T3 relay
   smoke script passes on the v3 contracts; `mailpit-otp` finds the v3
   mail.
7. Fresh install on the disposable k3d: `just provision` reaches
   `/healthz` = `204` on v3.3.0 and Layer 3 creates all groups and clients.
8. Rollback rehearsal on the sandbox: Rollback steps 1–6 bring back
   v2.15.0 with the same clients and groups and no `goose_db_version`.
   Then upgrade again and repeat steps 3–6.

Stop if Pocket ID, Argo CD SSO, or the sandbox Git revision is wrong. Do
not recreate the sandbox. After merge, point the sandbox back at `master`.
