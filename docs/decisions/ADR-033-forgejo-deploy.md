# ADR-033: Deploy Forgejo via Argo CD (dotfiles primary, GitHub push-mirror)

- Status: Proposed (draft, not yet accepted)
- Date: 2026-11-15
- Deciders: Vitaly Markov
- Related:
  - [issue #103](https://github.com/vymarkov/k8s-homelab/issues/103)
  - [ADR-005](ADR-005-sops-in-cluster.md) (day-2 secrets via SOPS Secrets Operator)
  - [ADR-006](ADR-006-pocket-id-oidc-deploy-order.md) (Pocket ID OIDC deploy order, wave ≥ 10)
  - [ADR-015](ADR-015-stakater-reloader.md) (Reloader annotations on the workload metadata)
  - [ADR-019](ADR-019-shared-platform-namespaces.md) (`platform-apps`)
  - [ADR-025](ADR-025-in-cluster-s3.md) (Garage, in-cluster S3; still Proposed)
  - [ADR-026](ADR-026-verdaccio-npm-registry.md) (new apps on k3d first, off on prod until enabled)
  - [ADR-027](ADR-027-github-self-hosted-runners.md) (GitHub Actions runners; out of scope here)

Refs #103

## Context

Issue #103 asks for a self-hosted Git forge. The Forgejo Helm chart
(`oci://code.forgejo.org/forgejo-helm/forgejo`, chart 17.3.2, appVersion
Forgejo 15.0.11) was checked directly on 2026-11-15. What it provides:

- **Repository data lives on a PVC.** `persistence` creates a RWO claim
  (default 10Gi) mounted as the repo data directory. Git objects are never
  stored in object storage.
- **No bundled database.** The only chart dependency is `common`. PostgreSQL
  is set through `gitea.config.database`, so the database comes from shared
  CNPG.
- **No S3 keys in values.** LFS, packages, attachments and avatars are set
  through passthrough `gitea.config.lfs`, `packages`, `attachment`, `storage`
  (app.ini). Credentials are injected from Secrets via
  `gitea.additionalConfigFromEnvs` or `additionalConfigSources`.
- **No Actions runners and no backup job.** Both must be provided by us.
- **OIDC.** `gitea.oauth` accepts `existingSecret` and `autoDiscoverUrl`, so
  Pocket ID can be wired without inline secrets.
- **Workload annotations.** `deployment.annotations` exists, which is where
  Reloader annotations go (ADR-015), not `podAnnotations`.

Verified against the Forgejo docs (`admin/config-cheat-sheet`,
`admin/setup/storage`, `admin/command-line`) on 2026-11-15:

- **S3-capable storage types:** attachments, LFS, avatars, repository avatars,
  repository archives, packages, Actions logs and Actions artifacts. Git
  repository data is not in this list.
- **S3 settings** use `STORAGE_TYPE = minio` with `MINIO_ENDPOINT`,
  `MINIO_ACCESS_KEY_ID`, `MINIO_SECRET_ACCESS_KEY`, `MINIO_BUCKET`,
  `MINIO_LOCATION`. `MINIO_USE_SSL` defaults to `false` and must be `true`
  for an external provider. `MINIO_BASE_PATH` must not be set in the
  `[storage]` section.
- **Compatibility risk:** the docs list the S3 type as tested only against
  MinIO (2021.3.17, 2023-08-23) and Garage v0.8.2. **Cloudflare R2 is not on
  the tested list.** It must be proven on k3d before this ADR is Accepted.
- **`forgejo dump`** "compresses all related files and database into zip",
  with `--database postgres` for the SQL dump (Forgejo's own export, not
  `pg_dump`), `--type` for the archive format, and `--file -` for stdout.
  Whether it also fetches LFS/attachment/package objects that live in S3
  is not stated and is not assumed.
- **k3d StorageClass:** `local-path` (default, `rancher.io/local-path`,
  reclaim policy `Delete`, `WaitForFirstConsumer`, no expansion). The chart
  PVC carries `helm.sh/resource-policy: keep`. Prod StorageClass was not
  checked (no prod context in this environment).

## Decision

1. **Scope: one repository.** Forgejo hosts **only `vymarkov/dotfiles`**.
   Other repositories stay on GitHub and are not migrated in this ADR.
2. **Role: primary for that repository, GitHub as a push-mirror.** Forgejo
   accepts pushes for `dotfiles`, and a push-mirror pushes the same refs to
   GitHub. GitHub is a read/backup copy, not the write target, for this repo.
3. **Storage.**
   - Repository data: RWO PVC (`forgejo-data`), default size, no S3.
   - LFS, attachments, packages: S3, with the provider set per environment.
     - **k3d (local cluster): always in-cluster Garage** (ADR-025), which is
       already on there (`object_storage_enabled = true` in
       `examples/complete`). Buckets are declared through
       `object_storage_buckets`.
     - **prod: external Cloudflare R2.** Garage stays off on prod. Bucket and
       keys are created outside the cluster.
     - S3 keys for both are **Terraform-seeded Secrets**, not SopsSecret (see
       Decision 7).
   - Buckets (four, one per environment and purpose):
     `forgejo-k3d-data`, `forgejo-k3d-backup` (Garage) and
     `forgejo-prod-data`, `forgejo-prod-backup` (R2).
4. **Backups.**
   - Target: **prod: Cloudflare R2** (S3-compatible, off-cluster). **k3d:
     in-cluster Garage** (the local cluster is disposable, so an off-cluster
     copy is not required there). Hetzner is not used.
   - Method: a CronJob running `forgejo dump --database postgres` against the
     repo PVC, uploading the archive to the `forgejo-<env>-backup` bucket.
     CNPG `ScheduledBackup` continues to cover the database separately, so a
     database restore does not depend on the dump.
   - The CronJob is gated by its **own** feature flag, separate from the
     Forgejo install flag, default off. Enabling it is an explicit step.
5. **Namespace and identity.** Namespace `platform-apps` (ADR-019),
   Argo entry `createNamespace: "false"`, ServiceAccount `forgejo`, PVC
   `forgejo-data`, no shared Secret reads outside `forgejo-*`.
6. **SSO.** Pocket ID as a Forgejo OpenID provider through `gitea.oauth` with
   `existingSecret`. Group `forgejo-users` and client `forgejo` created in
   Terraform Layer 3 (`terraform/pocketid-oidc.tf`), with `allowed_user_groups`.
7. **Secrets.**
   - **S3 keys (exception to ADR-005, owner decision 2026-11-15):** Terraform
     creates `Secret/forgejo-s3` (data bucket keys) and
     `Secret/forgejo-backup-s3` (backup bucket keys) in `platform-apps`,
     referenced as `kubernetes_namespace_v1.platform_apps.metadata[0].name`.
     Reason: the values are per cluster (Garage keys are generated per
     cluster, R2 keys per environment), so they cannot live in one git
     SopsSecret. Same pattern as `verdaccio-s3` (ADR-026). k3d values come
     from the committed `examples/complete/secrets.enc.yaml`; prod values
     from that cluster's `terraform.enc.tfvars`. Never in Helm values.
   - **Everything else** (database, OIDC client secret, GitHub mirror token)
     stays encrypted `SopsSecret` CRs (ADR-005). No inline values.
   - The implement PR adds this exception to the Day-2 secrets list in
     `AGENTS.md` (this ADR-only PR does not change `AGENTS.md`).
8. **Reloader.** `deployment.annotations` on the Forgejo Deployment lists every
   Secret it reads, including the Terraform-seeded `forgejo-s3`:
   `secret.reloader.stakater.com/reload: "<names>"`.
9. **Rollout.** Enabled on k3d first (`examples/complete`, literal `true`).
   Disabled on prod until the owner enables it. Wave ≥ 10, after CNPG and
   Pocket ID are Healthy.
10. **Terraform flags** (`terraform/variables.tf`, `bool`, default `false`):
    `forgejo_enabled` and `forgejo_backup_enabled`. The backup flag is
    independent of the install flag. `examples/complete/` uses literal `true`
    for `forgejo_enabled` and keeps `forgejo_backup_enabled` off unless the
    owner approves a variable or literal there (AGENTS.md).

## Consequences

- Git data is recoverable only with the PVC dump plus the CNPG backup plus the
  R2 archive. Losing the cluster alone does not lose repo data, because the
  dump is off-cluster.
- Push-mirror to GitHub requires a token with Contents write on
  `vymarkov/dotfiles` only. This is a new credential and goes through
  SopsSecret.
- S3 keys are in Terraform state (Neon `pg` backend on prod) because they are
  Terraform-seeded. State access therefore gives access to the buckets.
- Forgejo Actions and any runner pool are out of scope and will be decided in
  a separate ADR.
- Backstage integration is deferred.

## Open items

1. **R2 compatibility (prod only).** The Forgejo S3 type is documented as
   tested only with MinIO and Garage v0.8.2. R2 is not listed, and k3d uses
   Garage, so k3d cannot prove R2. Prove R2 in a disposable check with real
   R2 credentials (upload and read back an LFS object and an attachment)
   before prod is enabled. Fallback if it fails: another S3 provider on
   prod, decided then. Also note that the deployed Garage is v2.5.0 (ADR-025),
   newer than the documented tested v0.8.2, so the k3d Garage path needs its
   own check.
2. **Dump and S3 objects.** Confirm what `forgejo dump` does for LFS,
   attachment and package objects stored in S3 (included, skipped, or must be
   synced separately). Not stated in the docs.
3. **Prod StorageClass.** Confirm the StorageClass on prod before setting the
   PVC. k3d uses `local-path`, whose reclaim policy is `Delete`; the chart
   PVC keeps `helm.sh/resource-policy: keep`.
4. **Examples wrapper.** Decide whether `examples/complete/` gets a
   backup-flag literal (it must not get a new `variable` without approval).

## Acceptance (before this ADR moves to Accepted)

- Open items 1–4 resolved or explicitly deferred.
- Live k3d check per AGENTS.md: Argo app Synced/Healthy, a push to
  `dotfiles` succeeds, the push-mirror reaches GitHub, and the dump CronJob
  runs once and uploads to R2 with evidence recorded.
