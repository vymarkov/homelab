# ADR-043: Deploy Forgejo via Argo CD (dotfiles primary, GitHub push-mirror)

- Status: Proposed
- Date: 2026-11-15 (reviewed against `writing-an-adr` 2026-12-07)
- Deciders: owner
- Related:
  - [issue #103](https://github.com/vymarkov/k8s-homelab/issues/103)
  - [ADR-005](ADR-005-sops-in-cluster.md) (day-2 secrets via SOPS Secrets Operator)
  - [ADR-006](ADR-006-pocket-id-oidc-deploy-order.md) (Pocket ID OIDC deploy order, wave ≥ 10, seed group)
  - [ADR-012](ADR-012-argocd-pocket-id-oidc.md) (OIDC to Pocket ID, HTTPS callbacks)
  - [ADR-015](ADR-015-stakater-reloader.md) (Reloader annotations on the workload metadata)
  - [ADR-019](ADR-019-shared-platform-namespaces.md) (`platform-apps`)
  - [ADR-025](ADR-025-in-cluster-s3.md) (Garage, in-cluster S3)
  - [ADR-026](ADR-026-verdaccio-npm-registry.md) (`features.yaml` + profile overlay; TF-seeded S3 Secret precedent)
  - [ADR-027](ADR-027-github-self-hosted-runners.md) (GitHub Actions runners; out of scope here)
  - [ADR-035](ADR-035-argo-cluster-parameters.md), [ADR-040](ADR-040-consumer-overlay-values.md)
    (cluster parameters and consumer overlays: host names and per-cluster values)
  - [ADR-041](ADR-041-bitwarden-vaultwarden.md) (Vaultwarden: closest precedent for OIDC
    Secret, backup CronJob and k3d rollout)
- Numbering: drafted as ADR-033 in PR #110; that number is taken on `master` by
  [ADR-033](ADR-033-prefer-git-over-runtime-scripts.md), and ADR-042 is held by
  an open PR. Renumbered to **ADR-043**, the next free number after `master` and
  open PRs (`.agents/skills/writing-an-adr`).

Refs #103

## Context

Issue #103 asks for a self-hosted Git forge. The first use is one repository,
`vymarkov/dotfiles`, kept on the homelab with GitHub as a mirror. Other
repositories stay on GitHub.

### Findings (checked 2026-11-15)

Forgejo Helm chart `oci://code.forgejo.org/forgejo-helm/forgejo`, chart
**17.3.2**, appVersion **Forgejo 15.0.11**, read directly:

- **Repository data lives on a PVC.** `persistence` creates a RWO claim
  (default 10Gi) mounted as the data directory. Git objects are never stored
  in object storage. The PVC carries `helm.sh/resource-policy: keep`.
- **No bundled database.** The only chart dependency is `common`. PostgreSQL
  is set through `gitea.config.database` (app.ini `[database]`: `DB_TYPE`,
  `HOST`, `NAME`, `USER`, `PASSWD`); there is **no single URI key**. The
  database therefore comes from shared CNPG, and the one-URI rule needs an
  answer (Open question 5).
- **No S3 keys in values.** LFS, packages, attachments and avatars are set
  through passthrough `gitea.config.lfs`, `packages`, `attachment`, `storage`
  (app.ini). Credentials come from Secrets via `gitea.additionalConfigFromEnvs`
  (`FORGEJO__<section>__<KEY>` env) or `additionalConfigSources`.
- **No Actions runners and no backup job.** Both must be provided by us.
- **OIDC.** `gitea.oauth` accepts `existingSecret` and `autoDiscoverUrl`, so
  Pocket ID can be wired without inline secrets. The callback path is
  `/user/oauth2/<auth source name>/callback`.
- **Workload annotations.** `deployment.annotations` exists; Reloader
  annotations go there (ADR-015), not `podAnnotations`.

Forgejo docs (`admin/config-cheat-sheet`, `admin/setup/storage`,
`admin/command-line`):

- **S3-capable storage types:** attachments, LFS, avatars, repository avatars,
  repository archives, packages, Actions logs and Actions artifacts. Git
  repository data is not in this list.
- **S3 settings** use `STORAGE_TYPE = minio` with `MINIO_ENDPOINT`,
  `MINIO_ACCESS_KEY_ID`, `MINIO_SECRET_ACCESS_KEY`, `MINIO_BUCKET`,
  `MINIO_LOCATION`. `MINIO_USE_SSL` defaults to `false` and must be `true`
  for an external provider. `MINIO_BASE_PATH` must not be set in the
  `[storage]` section.
- **Compatibility risk:** the S3 type is listed as tested only against MinIO
  (2021.3.17, 2023-08-23) and Garage v0.8.2. **Cloudflare R2 is not on the
  tested list**, and the Garage deployed here (v2.5.0, ADR-025) is newer than
  the tested one.
- **`forgejo dump`** "compresses all related files and database into zip",
  with `--database postgres` for the SQL dump (Forgejo's own export, not
  `pg_dump`), `--type` for the archive format and `--file -` for stdout.
  Whether it also fetches LFS / attachment / package objects that live in S3
  is not stated and is not assumed (Open question 2).
- **k3d StorageClass:** `local-path` (default, `rancher.io/local-path`,
  reclaim policy `Delete`, `WaitForFirstConsumer`, no expansion). Prod
  StorageClass was not checked (no prod context in this environment).

### Findings (edition and repo, checked 2026-12-07)

- **Edition gate.** Forgejo is distributed under GPL v3+ (v9.0 and later) with
  no paid or enterprise edition; the FAQ mentions only optional professional
  services ([FAQ](https://forgejo.org/faq/)). OIDC login, push-mirrors, LFS and
  S3 storage are in the one edition this lab runs. Push mirrors to GitHub use
  a fine-grained personal access token as the password, and **force-push** to
  the remote ([repo-mirror](https://forgejo.org/docs/latest/user/repo-mirror/)).
- **Database settings.** `[database]` has `HOST`, `NAME`, `USER`, `PASSWD`,
  `PASSWD_URI` (a *file path* holding the password, e.g.
  `file:/etc/forgejo/db_passwd`), `SSL_MODE`, `SCHEMA` and pool settings; no
  connection URI / DSN key
  ([config cheat sheet](https://forgejo.org/docs/latest/admin/config-cheat-sheet/)).
- **OAuth2 callback.** The docs example for an OpenID Connect source named
  `Codeberg` uses `https://forgejo.example.com/user/oauth2/Codeberg/callback`
  ([oauth2-provider](https://forgejo.org/docs/latest/user/authentication/oauth2-provider/)),
  so the callback is `/user/oauth2/<source name>/callback`. Docs read are
  `latest` (v17); the implement PR re-checks against the chart's appVersion.
- **Pocket ID client secret.** The `pocketid` Terraform provider returns the
  client secret only at create time, so every confidential client here
  (`coder-oidc`, `vaultwarden-oidc`) is a **Terraform-seeded Secret**, listed
  in [docs/agents/secret-exceptions.md](../agents/secret-exceptions.md). A
  Git SopsSecret cannot hold it.
- **Reloader** already watches `platform-apps`
  (`argocd/platform/reloader/values.yaml`).
- **Garage** is on in `examples/complete` (`object_storage_enabled = true`)
  and buckets are declared through `object_storage_buckets`
  (`terraform/object-storage.tf`), as Vaultwarden's backup bucket is.

## Options

1. **Which forge.**
   - **Forgejo** (chosen): small, one edition, push-mirror and OIDC built in,
     official Helm chart. Cost: S3 compatibility with R2 is unproven; no
     single DB URI key.
   - Gitea: same code base; the company-led project and its Enterprise tier
     make the edition gate a recurring check. Rules out nothing technical.
   - GitLab CE: far heavier (Redis, Sidekiq, Gitaly, several GiB RAM) for one
     repository.
   - Stay on GitHub only: no work, but issue #103 is not met.
2. **Who deploys it.**
   - **Argo CD day-2 app**, toggled in `argocd/config/features.yaml` plus a
     profile overlay, Terraform only for the per-cluster pieces (OIDC client
     and Secret, S3 Secrets, buckets) (chosen). Cost: two places to enable
     (TF flag and overlay), as for Vaultwarden.
   - Terraform `helm_release`: one place, but day-2 apps are Argo's (ADR-002,
     ADR-003).
3. **Where repository data lives.**
   - **RWO PVC** (chosen): what the chart supports. Cost: one replica, and a
     backup pod must reach the same volume.
   - Object storage: not supported by Forgejo for Git data.
4. **Where LFS / attachments / packages live.**
   - **S3 per environment: Garage on k3d, Cloudflare R2 on prod** (chosen).
     Cost: R2 unproven (Open question 1); S3 keys in Terraform state.
   - Same PVC as the repositories: simplest, one backup path, but the PVC
     grows with every LFS object and has no expansion on `local-path`.
5. **Backups.**
   - **`forgejo dump` CronJob to an S3 backup bucket, behind its own flag**
     (chosen), plus CNPG backups for the database. Cost: a CronJob that must
     mount the RWO PVC (same node), and S3 objects may need their own copy
     (Open question 2).
   - CNPG backups only: the database is covered, the repositories are not.
   - Volume snapshots: no snapshot class on `local-path`.

## Decision

1. **Scope: one repository.** Forgejo hosts **only `vymarkov/dotfiles`**.
   Other repositories stay on GitHub and are not migrated in this ADR.
2. **Role: primary for that repository, GitHub as a push-mirror.** Forgejo
   accepts pushes for `dotfiles`, and a push-mirror pushes the same refs to
   GitHub. GitHub is a read/backup copy, not the write target, for this repo.
3. **Storage.**
   - Repository data: RWO PVC (`forgejo-data`), chart default size, no S3.
   - LFS, attachments, packages: S3, with the provider set per environment:
     **k3d: in-cluster Garage** (ADR-025), buckets through
     `object_storage_buckets`; **prod: Cloudflare R2**, bucket and keys made
     outside the cluster, Garage stays off on prod.
   - Buckets: `forgejo-k3d-data`, `forgejo-k3d-backup` (Garage) and
     `forgejo-prod-data`, `forgejo-prod-backup` (R2).
4. **Backups.**
   - Target: **prod: Cloudflare R2** (off-cluster). **k3d: in-cluster Garage**
     (the local cluster is disposable). Hetzner is not used.
   - Method: a CronJob running `forgejo dump --database postgres` against the
     repo PVC, uploading the archive to `forgejo-<env>-backup`. CNPG backups
     cover the database separately, so a database restore does not depend on
     the dump.
   - Gated by its **own** flag, separate from the install flag, default off.
5. **Namespace and identity.** Namespace `platform-apps` (ADR-019), Argo entry
   `createNamespace: "false"`, ServiceAccount `forgejo`, PVC `forgejo-data`,
   no Secret reads outside `forgejo-*`. The shared-namespace checklist
   ([docs/agents/shared-namespaces.md](../agents/shared-namespaces.md)) runs
   in the implement PR.
6. **Database.** Shared CNPG: a `Database` CR, a managed role, and the
   connection as **one URI in one Secret key** (`changing-app-secrets`).
   Forgejo has no URI key, so how the URI reaches the split `[database]`
   settings is Open question 5; the implement PR does not put split
   host/user/password values in Git or Helm values.
7. **SSO (Pocket ID).**
   - Forgejo OAuth2 auth source named `pocket-id` through `gitea.oauth` with
     `existingSecret` and `autoDiscoverUrl`
     (`<pocket-id URL>/.well-known/openid-configuration`).
   - Terraform Layer 3 (`terraform/pocketid-oidc.tf`): group `forgejo-users`,
     confidential client id `forgejo`, `allowed_user_groups` =
     `[forgejo-users]`, callback
     **`https://forgejo.<cluster domain>/user/oauth2/pocket-id/callback`**
     (host per ADR-035 cluster parameters; HTTPS only, ADR-012).
   - Group, client, Secret and outputs gated on
     `var.pocketid_oidc_enabled && var.forgejo_enabled` (issue #109); the
     group `depends_on` the one always-created seed group (ADR-006 401 race).
   - Argo wave **≥ 10**, after CNPG and Pocket ID are Healthy (ADR-006).
8. **Secrets.**
   - **Terraform-seeded (ADR-005 exceptions, same reason as `verdaccio-s3`,
     `vaultwarden-backup-s3` and `vaultwarden-oidc`: values are per cluster):**
     `Secret/forgejo-s3` (data bucket keys), `Secret/forgejo-backup-s3`
     (backup bucket keys) and `Secret/forgejo-oidc` (`key`, `secret` from the
     Pocket ID client) in `platform-apps`, namespace referenced as
     `kubernetes_namespace_v1.platform_apps.metadata[0].name`. k3d S3 values
     come from the shared Garage key; prod from the `forgejo_s3_*` variables in
     that cluster's tfvars in the private repo (owner decision Q9). The S3 keys
     being TF-seeded is an owner decision of 2026-11-15; the implement PR adds all three to
     [docs/agents/secret-exceptions.md](../agents/secret-exceptions.md).
   - **SopsSecret (ADR-005):** the database URI, the CNPG role password, the
     Forgejo admin account, and the GitHub push-mirror token. Never Helm
     values.
9. **Reloader.** `deployment.annotations` on the Forgejo Deployment lists
   **every** Secret it reads (`secret.reloader.stakater.com/reload`),
   including the TF-seeded ones, plus any ConfigMap it reads
   (`configmap.reloader.stakater.com/reload`). `platform-apps` is already
   watched. The backup CronJob is not a Reloader target (each run reads the
   Secret fresh).
10. **Rollout.** Argo entry `app-forgejo` off in `argocd/config/features.yaml`,
    on in `features.k3d.yaml`; prod stays off until the owner flips
    `features.prod.yaml`. Terraform flags (`terraform/variables.tf`, `bool`,
    default `false`): `forgejo_enabled` (OIDC, S3 Secrets, buckets) and
    `forgejo_backup_enabled` (backup bucket, Secret and CronJob), independent
    of each other. `examples/complete/` sets `forgejo_enabled = true` as a
    literal (AGENTS.md); the backup literal is Open question 4.

## Consequences

- Git data is recoverable only with the PVC dump plus the CNPG backup (plus
  the S3 objects, Open question 2). On prod the dump is off-cluster on R2, so
  losing the cluster alone does not lose repository data.
- The backup CronJob mounts the RWO PVC, so it must run on the node that holds
  it (pod affinity to the Forgejo pod). Fine on single-node k3d; required on
  multi-node prod.
- Push-mirror to GitHub needs a fine-grained token with Contents write on
  `vymarkov/dotfiles` only. It is a new credential and goes through a
  SopsSecret; it is set on the mirror through the Forgejo API or UI, so it
  also lives in the Forgejo database.
- S3 keys and the OIDC client secret are in Terraform state (Neon `pg` backend
  on prod), so state access gives bucket and client access.
- **Auth quirks.** Forgejo matches OIDC users by the auth source name; renaming
  `pocket-id` breaks existing logins. Pocket ID users must be in
  `forgejo-users` or Pocket ID refuses the login. Callbacks must be HTTPS
  (Tailscale Ingress), as in ADR-012.
- Forgejo Actions and any runner pool are out of scope (separate ADR).
- Backstage integration is deferred.

## Open questions for the owner

Answered by the owner on 2026-12-07: see [Owner decisions](#owner-decisions-2026-12-07).
The options below are kept as asked.

1. Cloudflare R2 for prod LFS/attachments and backups: R2 is not on Forgejo's
   tested S3 list, and k3d (Garage) cannot prove it.
   - A: prove R2 with a disposable check (real R2 keys; upload and read back
     an LFS object and an attachment) before prod is enabled — cost: needs R2
     credentials and one manual run.
   - B: use another S3 provider on prod — cost: a new provider, re-opens
     Decision 3.
   - Something else: <owner's answer>
   - Recommendation: A, because prod is off until then anyway.
2. Does `forgejo dump` include LFS / attachment / package objects stored in
   S3?
   - A: verify on k3d; if they are missing, the backup job also mirrors the
     data bucket to the backup bucket — cost: a second step in the CronJob.
   - B: accept that S3 objects have no backup in v1 — cost: LFS and
     attachments are lost with the bucket.
   - Something else: <owner's answer>
   - Recommendation: A, because the docs do not say, and a test is cheap.
3. Prod StorageClass for `forgejo-data`.
   - A: check it when prod is enabled; prod stays off until then — cost: one
     more check at enable time.
   - B: pin a StorageClass now — cost: a guess without a prod context.
   - Something else: <owner's answer>
   - Recommendation: A.
4. Backup flag in `examples/complete/`.
   - A: literal `forgejo_backup_enabled = true` (a literal is allowed; no new
     variable) so k3d proves the backup and the restore — cost: one more
     CronJob on k3d.
   - B: keep it off on k3d — cost: the backup path is untested.
   - Something else: <owner's answer>
   - Recommendation: A, because an untested backup is not a backup.
5. Database URI: Forgejo only has split `[database]` settings.
   - A: keep one URI key in the SopsSecret and split it at pod start (an init
     step parses the URI into `FORGEJO__database__*` for the chart's
     config step) — cost: a small script in values; it assumes nothing about
     CNPG, so the one-URI rule holds.
   - B: an exception: split keys (`host`, `user`, `password`, `name`) in the
     SopsSecret — cost: breaks the one-URI rule; ask-first per AGENTS.md.
   - Something else: <owner's answer>
   - Recommendation: A.
6. Git transport.
   - A: HTTPS only, through the Tailscale Ingress; SSH off — cost: pushes use
     an access token / credential helper.
   - B: SSH as well, through a Tailscale LoadBalancer Service — cost: another
     Tailscale device and host key management.
   - Something else: <owner's answer>
   - Recommendation: A for v1.
7. Account creation.
   - A: registration closed; OIDC auto-registration on (Pocket ID group
     `forgejo-users` is the gate); one local admin from a SopsSecret as
     break-glass — cost: a stored admin password.
   - B: OIDC only, no local admin — cost: no way in when Pocket ID is down.
   - Something else: <owner's answer>
   - Recommendation: A.

## Implementation notes (k3d, 2026-12-07)

Implemented on the k3d sandbox in the implementation PR (spec
[2026-12-07](../superpowers/specs/2026-12-07-forgejo-implementation-design.md), runbook
[forgejo.md](../runbooks/forgejo.md)). The status stays **Proposed**: the owner accepts. What
the run settled, per open question above:

- **OQ2 (dump vs S3 objects): answered.** `forgejo dump` includes the LFS and attachment
  objects that live in S3 (`data/lfs/…`, `data/attachments/…` in the archive). No bucket
  sync is needed.
- **Open item from Context ("`forgejo dump` covers PostgreSQL or `pg_dump` is needed"):
  `pg_dump` is needed.** The dump's `forgejo-db.sql` lists tables alphabetically, so a table
  with a foreign key (`access_token_resource_repo` → `repository`) precedes its parent and
  `psql` cannot replay it; a two-pass replay silently doubles rows of tables without a
  unique key. The CronJob therefore also writes a `pg_dump --format=custom` file with the
  same timestamp, and the restore Job uses `pg_restore`. Decision 4's "CNPG backups cover the
  database separately" still holds.
- **OQ4 (backup flag in `examples/complete`):** first shipped on (`true` + `values-backup.yaml`
  in the k3d overlay) to prove backup and restore; then turned **off** on k3d by the owner
  (see below). The flag gates only `Secret/forgejo-backup-s3`; the CronJob is Argo values
  (`values-backup.yaml`), opt-in per overlay.
- **OQ5 (one URI):** one URI in `Secret/forgejo-db`; the chart's `initPreScript` splits it
  into `[database]` settings in memory (tested in `scripts/test-forgejo-db-uri.sh`). No split
  values in Git or Helm values.
- **OQ6, OQ7:** HTTPS only (SSH off); OIDC auto-registration with registration closed and a
  local break-glass admin in a SopsSecret.
- **Deviations from the Decision text:** `Secret/forgejo-oidc` (keys `key`, `secret`) is
  added to the Terraform-seeded exceptions (D8; the Pocket ID provider returns the client
  secret only at create time). No SopsSecret for the GitHub mirror token (it is created once
  through the Forgejo API by the owner and then lives in Forgejo's database). The archive
  holds `app.ini` with `SECRET_KEY`, the database password and the S3 keys: the backup
  bucket is secret-bearing.
- **Not proven here:** R2 on prod (OQ1) and the prod StorageClass (OQ3); both stay owner
  steps in the runbook.

## Owner decisions (2026-12-07)

Asked one at a time after the first implementation; they replace the agent's interim choices.

| # | Question | Owner decision |
| --- | --- | --- |
| OQ1 | R2 for prod | Prove R2 with a disposable check before prod is enabled; Decision 3 stands. |
| OQ2 | S3 objects in the backup | `forgejo dump` only (it includes the objects); no bucket sync. |
| OQ3 | Prod StorageClass | Check at prod enable time; if the default does not fit, set `persistence.storageClass` in that cluster's overlay values (ADR-040). No namespace-level default exists in Kubernetes. |
| OQ4 | Backup on k3d | **Off**: `forgejo_backup_enabled = false` in `examples/complete`, `values-backup.yaml` not in the k3d overlay. A restore drill turns both on temporarily (runbook). |
| OQ5 | One database URI | Keep the `initPreScript` bash parser. `trurl` was considered (decodes and reads `sslmode`, but is not in the Forgejo image, so it needs an own image rebuilt per Forgejo release) and `curl -w '%{url.*}'` (in the image, but no percent-decoding or query lookup). |
| OQ6 | Git transport | HTTPS only. |
| OQ7 | Accounts | Pocket ID auto-registration + local break-glass admin, as implemented; the untested "Pocket ID down at pod start" risk stays documented. |
| Q8 | GitHub mirror credential | Forgejo's built-in push-mirror over HTTPS with a fine-grained token (Contents write on `vymarkov/dotfiles` only), created once by the owner (runbook). Forgejo's SSH push-mirror (generated Ed25519 deploy key, no LFS) is the noted alternative. |
| Q9 | S3 Secrets without Garage | Terraform variables now: `forgejo_s3_endpoint`, `forgejo_s3_region`, `forgejo_s3_access_key_id`, `forgejo_s3_secret_access_key` (default null = Garage). Proven on k3d by pointing them at Garage; R2 itself stays OQ1. |
| Q10 | `app-forgejo-database` in the base features | Yes (empty database and role on prod), as Vaultwarden. |
| Q11 | Sandbox host `forgejo-<env>` | Keep. |
| Q12 | Pocket ID test users | The agent creates and deletes throwaway users on k3d. |
| Q13 | Admin e-mail | Neutral `forgejo-admin@localhost.invalid` in Git; a real address goes in the cluster's private overlay (`overlay/app-forgejo.yaml`, ADR-040). |
| Q14 | Backup consistency | No quiescing: dump and `pg_dump` run back to back. |

## Test plan

On the reused k3d sandbox (`testing-app-changes` skill), evidence in the
implement PR:

- Argo `app-forgejo` (and its database app) Synced / Healthy; pod Ready;
  Reloader annotation lists every Secret the Deployment reads.
- Forgejo UI reachable over the Tailscale HTTPS host.
- SSO: a user in `forgejo-users` logs in through Pocket ID; a user outside
  the group is refused.
- `dotfiles` created on Forgejo; `git push` over HTTPS succeeds; an LFS object
  and an attachment land in the Garage data bucket.
- Push-mirror: a push reaches the GitHub mirror target (a throwaway test
  repository on k3d, not the real `vymarkov/dotfiles`).
- Backup: the CronJob, triggered once, uploads an archive to
  `forgejo-k3d-backup`; restoring it into a fresh PVC and database brings
  back the repository (Open question 2 answered by this run).
- Prod: nothing enabled; R2 is proven separately (Open question 1).
