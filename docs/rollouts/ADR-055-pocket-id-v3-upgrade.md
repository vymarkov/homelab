# ADR-055 rollout — Pocket ID v2.15.0 → v3.3.0

- ADR: [ADR-055](../decisions/ADR-055-pocket-id-v3-upgrade.md) (Accepted,
  owner, 2026-12-22)
- Implementation PR: [PR #7](https://forgejo.tailc64409.ts.net/vymarkov/homelab/pulls/7) (Forgejo `vymarkov/homelab`; unmerged)
- Target release: pending until a tag is published.

## Scope

**Starting point:** Pocket ID `v2.15.0` on CNPG PostgreSQL, Terraform module
with provider `trozz/pocketid ~> 2.4.2`, one module revision `<OLD_REV>` (the
`master` commit just before this PR merges).

**Target:** image `ghcr.io/pocket-id/pocket-id:v3.3.0` pinned by digest
(`sha256:61e663…aa75`), provider `pocket-id/pocketid ~> 3.1`
(3.1.0 in the lockfiles), module revision `<NEW_REV>` (the merge commit).

**What changes in the module**

- `argocd/apps/pocket-id/values.yaml`: new image, `FILE_BACKEND=database`
  (uploads move into the `pocketid` database), a readiness probe on
  `/healthz` (no liveness probe).
- `terraform/providers.tf` and the four `.terraform.lock.hcl` files.
- k3d only (`mailpit_enabled`): the `pocket-id-smtp` ConfigMap uses the v3
  variable names. A deployment without that ConfigMap is not affected.
- Scripts: `images/t3-relay/smoke.sh` and `just mailpit-otp` use the v3 API
  paths and mail subject.

**Breaking and irreversible**

- The first v3 start migrates the database in place. **The only way back to
  v2 is restoring a backup** (Recovery).
- Every login is down while the migration runs (HTTP `503`; seconds on a
  small database). Pocket ID's own browser sessions end: users sign in to
  Pocket ID again. Refresh tokens and the signing key survive, so apps that
  refresh keep their sessions.
- Provider 3.x works with Pocket ID v3 only; provider 2.x with v2 only. They
  cannot be applied in one step, hence **two Terraform applies**.
- Admin API paths move to `/api/admin/…`. A private script on the old paths
  breaks.
- Merging this PR must not upgrade a deployment that pins its code revision
  (step 1).

## Prerequisites

Tools: `terraform` at the version in `mise.toml`, `kubectl`, `age`, `sops`,
and `pg_dump` / `pg_restore` / `psql` (run them inside the CNPG primary pod).

Cluster and access:

- The consumer root module (the directory that runs `terraform plan`/`apply`
  for this deployment), kubectl context of the target cluster, Pocket ID
  healthy on `v2.15.0` (a healthy v2 pod proves `ENCRYPTION_KEY` still
  decrypts the stored keys).
- Egress from the `pocket-id` pod to GitHub release assets
  (`pocket-id/upgrade`): the first v3 start downloads a one-time upgrade
  tool. Without that egress, mount the original
  `pocket-id-upgrade_linux_<arch>.gz` at `/app/` with an initContainer and an
  `emptyDir` (a ConfigMap is too small). amd64 and arm64 only.
- The `pocketid` database is on the shared CNPG cluster `postgresql` in
  namespace `postgresql`.

Backups (all required; no `phase: completed` means no upgrade). Print no
values:

1. `DB_CONNECTION_STRING` in Secret `pocket-id-db` starts with `postgres://`
   or `postgresql://` and names database `pocketid`.
2. `pg_dump -Fc` of `pocketid` from the CNPG primary **with owners** (no
   `--no-owner`). Encrypt it with age to your key and keep it off the
   cluster. Prove it restores: `pg_restore` into a scratch database, then
   drop the scratch database. `pg_restore --list` alone proves nothing.
3. An on-demand CNPG `Backup` with `spec.cluster.name: postgresql` and a
   unique name, `phase: completed`. This needs S3 and WAL archiving enabled
   first (off by default). Record the backup name and recovery point.
4. `terraform state pull` of the consumer root, encrypted the same way, plus a
   copy of the current `.terraform.lock.hcl`.
5. Inventory the callback URLs of **every** live Pocket ID client, including
   clients outside Terraform. A non-loopback `http://` callback is refused by
   v3: move that app to HTTPS first, or get an explicit
   `ALLOW_INSECURE_CALLBACK_URLS` exception (it is global to the IdP).
   Loopback (`localhost`, `127.0.0.1`) is fine.

Owner's deployment: items 2 and 3 were completed and verified on 2026-12-23;
names and recovery point are kept privately.

## Upgrade

Run Terraform from the **consumer root module**, never from this
repository's `terraform/`. Stop other Terraform runs on that state until
step 5 ends.

1. **Freeze the code revision before merge.** In the consumer root module set
   `argocd_code_revision = "<OLD_REV>"` and apply, so merging this PR changes
   nothing. (This pins every app on that revision until step 3.)
2. Take every backup in **Prerequisites**.
3. **Apply 1 — still module source and provider of v2.** Change only
   `argocd_code_revision` to `<NEW_REV>`. Keep the old module source and the
   old lockfile (provider `trozz/pocketid 2.4.2`).

   ```bash
   terraform plan -input=false -out=apply1.plan      # full refresh against v2
   terraform show apply1.plan                        # must be exactly the argocd_root change
   terraform apply -input=false apply1.plan
   ```

   Stop if the plan contains anything besides `argocd_root`.
4. **Wait for v3. Run no Terraform in between** (provider 2.4.2 fails against
   v3):

   ```bash
   kubectl -n argocd annotate application root argocd.argoproj.io/refresh=hard --overwrite
   kubectl -n argocd get application platform-pocket-id -o jsonpath='{.status.sync.status}/{.status.health.status}{"\n"}'
   kubectl -n pocket-id rollout status deploy/platform-pocket-id --timeout=600s
   kubectl -n pocket-id logs deploy/platform-pocket-id | grep -i 'upgrad'   # "Upgrading to Pocket ID v3", "Upgraded to Pocket ID v3"
   kubectl -n pocket-id get deploy platform-pocket-id -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'
   ```

   Then check from a host that reaches Pocket ID (`<issuer>` is your
   `APP_URL`): `curl -s -o /dev/null -w '%{http_code}\n' <issuer>/healthz`
   returns `204` (it is `503` during the migration; the pod is not Ready until
   then), and `<issuer>/.well-known/openid-configuration` answers. After an
   unclean v2 stop the first v3 start can exit with
   `already one instance … running`; check that the old pod is gone and let it
   restart before calling it a failure.
5. **Apply 2 — provider switch.** In the consumer root module bump the module
   source to `<NEW_REV>` (the code under `terraform/`), then **in this
   order** (checked on the sandbox, see Verification):

   ```bash
   terraform init -input=false           # installs pocket-id/pocketid 3.x; keep the lockfile of other providers
   terraform state replace-provider registry.terraform.io/trozz/pocketid registry.terraform.io/pocket-id/pocketid
   terraform init -input=false           # again, now nothing references trozz
   terraform plan -input=false -out=apply2.plan   # full plan WITH refresh
   terraform show apply2.plan
   ```

   - Run `init` **before** `replace-provider`: with the new module the old
     plugin set no longer matches the lockfile and `state` commands fail
     ("installed provider plugins are not consistent"). The first `init` also
     downloads the latest `trozz/pocketid` because the state still names it;
     that is expected, and the lockfile entry it adds can be dropped
     afterwards.
   - Avoid `init -upgrade` here: it also moves every other provider in your
     lockfile (the sandbox lockfile changed by about 70 lines). Use it only
     on purpose, in its own change.
   - Back up the state before `replace-provider` (Prerequisites, item 4).

   Any create, delete, replace or change on an **existing** `pocketid_*`
   resource (ids, groups, client secrets) **stops the rollout**; do not apply.
   Everything else in the plan is that module revision's normal drift: review
   it as usual. A consumer on an older module revision may also see new
   resources from other ADRs: check for a new Tailscale Ingress host (one
   Let's Encrypt certificate each) before applying. Then
   `terraform apply -input=false apply2.plan`; a second full plan shows
   `No changes`.

   Do not use `-refresh=false` or `-target`: apply 1 runs while v2 is still
   up, and `argocd_root` depends on `helm_release.argocd`, which reads
   `pocketid_client.argocd`.

**Fork or new deployment (no v2 data):** no migration. Use module revision
`<NEW_REV>`, provider `pocket-id/pocketid`, and a normal first apply. Layer 3
creates the groups and clients once Pocket ID answers `/healthz` `204`.

## Verification

| Stage | Pass | Stop |
| --- | --- | --- |
| Before apply 1 | Backups done; plan is only `argocd_root` | Any other change, or a non-loopback `http://` callback |
| After sync | Deployment image is `v3.3.0@sha256:61e663…aa75`; log shows the upgrade finished; `/healthz` `204`; OIDC discovery answers; readiness was false while it answered `503` | Pod not Ready after the upgrade log; `/healthz` stays `503` |
| After apply 2 | Plan has no change to any `pocketid_*`; client secrets in state unchanged | Any `pocketid_*` create, delete, replace or change |
| Functional | Browser login through Pocket ID for each consumer app; a user outside the allowed group is refused; a session of a consuming app opened before the upgrade is still valid; upload a user avatar, restart the pod, the avatar stays (`FILE_BACKEND=database`; the app logo cannot be uploaded while `UI_CONFIG_DISABLED=true`, as on k3d: HTTP 403 `ui_config_disabled`) | Login fails, group gate broken |
| k3d only | `mailpit-otp` finds the v3 mail; `images/t3-relay/smoke.sh` passes | — |

Evidence status for this PR: see the PR's **Live k3d verification** comment
for what was run on the sandbox (migration, `/healthz`, avatar persistence,
apply 2 with no `pocketid_*` change, the v3 email-code flow, group gate). Steps that need your production data (the
backups, callback inventory, apply 1 against your real state) are **not**
covered by that evidence; they are consumer-specific and untested here. An
earlier disposable-Docker experiment (ADR-055, "Experiment") covered the
`pocketid_*` provider switch, the migration, the session behavior and the
restore.

## Recovery

The upgrade cannot be reversed in place. Roll back by restoring the
pre-upgrade `pocketid` dump.

1. With Argo running, set `argocd_code_revision` back to `<OLD_REV>` in the
   consumer root (old module source, provider 2.4.2; the plan is only
   `argocd_root`; use `-refresh=false` only if the IdP is down). Wait until
   the Deployment shows `v2.15.0`. v2 failing on the v3 database is expected
   and writes nothing. Reverting the revision also reverts every other app on
   that revision.
2. Pause Argo: scale `argocd-application-controller` to 0 and wait for its pod
   to go, then scale `platform-pocket-id` to 0. Do not touch the `Database`
   CR.
3. On the CNPG primary, as `postgres`:
   `DROP DATABASE pocketid WITH (FORCE)`, `CREATE DATABASE pocketid OWNER
   pocketid`, then `pg_restore --exit-on-error --single-transaction` of the
   dump. Do **not** use `pg_restore --clean` over the v3 database: it leaves
   v3 tables and `goose_db_version`, and a later upgrade then skips the
   migration.
4. Before starting Pocket ID: `schema_migrations` exists, `goose_db_version`
   does not, and the user, client and group counts match the pre-upgrade
   record.
5. Scale the Argo controller back to 1. Check health, login, clients and
   groups.
6. If apply 2 already ran: old module source and lockfile,
   `terraform state replace-provider registry.terraform.io/pocket-id/pocketid
   registry.terraform.io/trozz/pocketid`, then a full plan with no changes.
   Push the encrypted `state pull` copy only as a last resort; it also rolls
   back every other resource.
7. Only if the dump cannot be restored: the CNPG `Backup` of the whole
   cluster. It rolls back **every** app's data to its recovery point.

Downgrading the module or image alone does not undo the data migration. A
restore from a v2-era backup runs the v3 upgrade again on first start, so it
needs the same GitHub egress or the offline `.gz`.
