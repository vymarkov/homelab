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

Unverified in this draft: the exact list of Forgejo's S3-backed storage types
(LFS, attachments, packages) is from prior knowledge and must be checked
against Forgejo's configuration reference before implementation.

## Decision

1. **Scope: one repository.** Forgejo hosts **only `vymarkov/dotfiles`**.
   Other repositories stay on GitHub and are not migrated in this ADR.
2. **Role: primary for that repository, GitHub as a push-mirror.** Forgejo
   accepts pushes for `dotfiles`, and a push-mirror pushes the same refs to
   GitHub. GitHub is a read/backup copy, not the write target, for this repo.
3. **Storage.**
   - Repository data: RWO PVC (`forgejo-data`), default size, no S3.
   - LFS, attachments, packages: S3 via an **external bucket on both k3d and
     prod**, not in-cluster Garage. Provider is S3-compatible; Cloudflare R2
     is assumed unless the owner says otherwise. Bucket and keys are created
     outside the cluster and delivered through SopsSecret (ADR-005). Garage
     (ADR-025) is not used by Forgejo in this ADR.
4. **Backups.**
   - Target: **Cloudflare R2** (S3-compatible, off-cluster). Not Hetzner, not
     in-cluster Garage.
   - Method: a CronJob running `forgejo dump` against the repo PVC, uploading
     the archive to R2. CNPG `ScheduledBackup` continues to cover the
     database (see Open items on the dump/DB split).
   - The CronJob is gated by its **own** feature flag, separate from the
     Forgejo install flag, default off. Enabling it is an explicit step.
5. **Namespace and identity.** Namespace `platform-apps` (ADR-019),
   Argo entry `createNamespace: "false"`, ServiceAccount `forgejo`, PVC
   `forgejo-data`, no shared Secret reads outside `forgejo-*`.
6. **SSO.** Pocket ID as a Forgejo OpenID provider through `gitea.oauth` with
   `existingSecret`. Group `forgejo-users` and client `forgejo` created in
   Terraform Layer 3 (`terraform/pocketid-oidc.tf`), with `allowed_user_groups`.
7. **Secrets.** Every app credential (database, Garage keys, R2 keys, OIDC
   client secret, mirror token) goes through encrypted `SopsSecret` CRs
   (ADR-005). No Terraform seeding and no inline values.
8. **Reloader.** `deployment.annotations` on the Forgejo Deployment lists every
   Secret it reads: `secret.reloader.stakater.com/reload: "<names>"`.
9. **Rollout.** Enabled on k3d first (`examples/complete`, literal `true`).
   Disabled on prod until the owner enables it. Wave ≥ 10, after CNPG and
   Pocket ID are Healthy.

## Consequences

- Git data is recoverable only with the PVC dump plus the CNPG backup plus the
  R2 archive. Losing the cluster alone does not lose repo data, because the
  dump is off-cluster.
- Push-mirror to GitHub requires a token with Contents write on
  `vymarkov/dotfiles` only. This is a new credential and goes through
  SopsSecret.
- Forgejo Actions and any runner pool are out of scope and will be decided in
  a separate ADR.
- Backstage integration is deferred.

## Open items

1. **Dump vs. database.** Confirm whether `forgejo dump` includes the
   PostgreSQL data or whether `pg_dump` is needed in the CronJob. Until
   confirmed, the CronJob is not assumed to cover the database.
2. **Forgejo S3 types.** Verify which storage types Forgejo 15 supports on
   S3 (LFS, attachments, packages, avatars).
3. **Bucket provider.** Decided: external S3-compatible bucket. Confirm the
   provider (R2 assumed) and the bucket names for k3d and prod, which must be
   separate.
4. **StorageClass.** Confirm the storage class on k3d and prod before setting the
   PVC (`kubectl get sc` after `just k3d-up`).
5. **Feature flag names.** Pick the Terraform variable names for the backup
   CronJob flag (per AGENTS.md: `<component>_*`, default false) and confirm the
   Forgejo install flag.

## Acceptance (before this ADR moves to Accepted)

- Open items 1–5 resolved or explicitly deferred.
- Live k3d check per AGENTS.md: Argo app Synced/Healthy, a push to
  `dotfiles` succeeds, the push-mirror reaches GitHub, and the dump CronJob
  runs once and uploads to R2 with evidence recorded.
