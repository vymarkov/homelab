# ADR-049: Move Immich from TrueNAS into the Kubernetes cluster (Argo CD)

- Status: Accepted (owner, 2026-12-09) — implement not started; cutover gated
- Date: 2026-12-09
- Deciders: owner
- Related:
  - [issue #106](https://github.com/vymarkov/k8s-homelab/issues/106)
  - [ADR-001](ADR-001-truenas-immich-terraform.md) (Immich on TrueNAS;
    historical Superseded/moved — this ADR is the cluster decision)
  - [issue #70](https://github.com/vymarkov/k8s-homelab/issues/70) (shared Redis
    ADR — Immich needs Redis/Valkey)
  - [ADR-002](ADR-002-argocd-gitops-minimal-terraform.md), [ADR-003](ADR-003-two-command-platform-bootstrap.md)
  - [ADR-005](ADR-005-sops-in-cluster.md), [ADR-006](ADR-006-pocket-id-oidc-deploy-order.md),
    [ADR-012](ADR-012-argocd-pocket-id-oidc.md), [ADR-015](ADR-015-stakater-reloader.md)
  - [ADR-019](ADR-019-shared-platform-namespaces.md)
  - [ADR-025](ADR-025-in-cluster-s3.md) (not a substitute for the photo library PVC/NFS)
  - [ADR-035](ADR-035-argo-cluster-parameters.md), [ADR-040](ADR-040-consumer-overlay-values.md)
- Numbering: **ADR-049** after ADR-048 (Mattermost Proposed on a separate
  parked PR; numbers reserved together, docs split).

Refs #106

## Context

Immich runs on TrueNAS today (ADR-001; Terraform root moved to private
`homelab-infra`). Issue #106 asks whether to move it into the homelab
Kubernetes cluster under Argo CD, and what that means for Postgres
(VectorChord), Redis/Valkey, library storage, ML workers, migration, and SSO.

### Findings (checked 2026-12-09; chart values re-checked same day)

- **F1. Chart.** Official chart is **OCI only**:
  `oci://ghcr.io/immich-app/immich-charts/immich` (HTTP Helm repo removed).
  Latest chart pulled: **0.13.4** (digest
  `sha256:9957cfe69ed64f4d4550f39b369c6cf3b2b040bb4d9a5abdced9a60c1153093f`),
  chart `appVersion: v3.2.0` (default `controllers.main.containers.main.image.tag`).
  Immich app latest GitHub release **v3.4.2** (2026-11-18) — the chart does
  **not** auto-follow every Immich tag; implement must set `image.tag`
  explicitly ([immich-charts README](https://github.com/immich-app/immich-charts)).
- **F2. Chart-owned vs external deps (values 0.13.4).** Required external:
  (1) **library PVC** — `immich.persistence.library.existingClaim` (chart does
  **not** create the library volume); (2) **PostgreSQL with VectorChord** —
  chart comments show `DB_*` env pointing at an external service (example
  CNPG RW). Optional in-chart: **Valkey** via `valkey.enabled` (default
  **false**); when enabled, default `REDIS_HOSTNAME` is
  `{{ .Release.Name }}-valkey` (`docker.io/valkey/valkey:9.1.2-alpine`). Shared
  Redis (#70) is still open; OneTimeSecret used dedicated Valkey (ADR-028).
  Chart-native Valkey is the natural Immich-local choice and does **not** need
  #70.
- **F3. Postgres / VectorChord vs shared CNPG.** Immich's example CNPG manifest
  uses `ghcr.io/cloudnative-pg/postgresql:18.6-standard-trixie` with
  `shared_preload_libraries: [vchord.so]` and an extension image
  `ghcr.io/tensorchord/vchord-scratch:pg18-…`
  ([immich-charts `local/cloudnative-pg.yaml`](https://github.com/immich-app/immich-charts/blob/main/local/cloudnative-pg.yaml)).
  This lab's shared CNPG cluster (`argocd/platform/cnpg-cluster`, chart
  cloudnative-pg **0.29.0**) is a **general** Postgres for many apps — it does
  **not** currently ship VectorChord. Putting VectorChord on the shared
  cluster couples Immich's extension/major version to every other app.
  **Likely need a dedicated CNPG `Cluster` (or a carefully gated shared upgrade)
  — open question.** Immich docs: DB data location must **not** be a network
  share ([Docker Compose install](https://docs.immich.app/install/docker-compose/)).
- **F4. OIDC.** Immich supports OpenID Connect (confidential client; redirect
  URIs include web `/auth/login`, `/user-settings`, and mobile
  `app.immich:///oauth-callback`)
  ([Immich OAuth docs](https://docs.immich.app/administration/oauth)). Fits
  Pocket ID; wave ≥ 10; group-restricted client.
- **F5. Library storage.** Photos are large and already on TrueNAS `main`.
  Options: keep library on TrueNAS via **NFS PVC**, or copy into in-cluster
  disks. This repo has **no NFS CSI / NFS StorageClass** today — hybrid NFS
  implies adding an NFS provisioner/static PV (and verifying pod egress to
  TrueNAS from k3d/prod). ML / hardware accel (GPU) is optional and
  node-specific; chart `machine-learning.enabled: true` by default with
  cache as `emptyDir` (optional PVC to avoid re-download).
- **F6. Migration path.** Official path is **database dump + `UPLOAD_LOCATION`
  folders**, not copying live PG data dirs
  ([Backup and Restore](https://docs.immich.app/administration/backup-and-restore/)):
  dump on TrueNAS → empty VectorChord Postgres in-cluster → mount/copy
  `backups`, `encoded-video`, `library`, `profile`, `thumbs`, `upload` →
  restore via Immich onboarding/admin. Same Immich major/minor at cutover
  reduces risk; pin chart `image.tag` to match the TrueNAS version for the
  cutover window.
- **F7. ADR-001.** If Immich leaves TrueNAS as the primary deploy, ADR-001
  remains historical (**Superseded**) and this ADR becomes the live decision.
  A rollback plan back to TrueNAS should stay documented until cutover is
  proven.

## Options

1. **Move Immich to the cluster (Argo CD + official OCI chart).** Cost: dedicated
   Postgres-with-VectorChord and Redis/Valkey story; migration downtime/risk;
   ML resource planning.
2. **Keep Immich on TrueNAS (status quo).** Cost: stays outside GitOps; #106
   closes as won't-move. Rules out cluster SSO/GitOps for Immich.
3. **Hybrid:** Immich app in-cluster, library still on TrueNAS over NFS.
   Cost: NAS dependency for reads/writes; still need VectorChord Postgres in
   the cluster.

## Decision

1. **Target deploy:** official Immich Helm chart via Argo CD
   (`oci://ghcr.io/immich-app/immich-charts/immich`, pin chart **0.13.4+** and an
   explicit Immich `image.tag`).
2. **k3d first**, prod off until the owner enables; consumer overlays for
   hosts (ADR-040).
3. **Auth:** Pocket ID OIDC in v1 — group `immich-users`, confidential client
   `immich`, callbacks for Tailscale HTTPS web URLs **and**
   `app.immich:///oauth-callback`. Wave ≥ 10. TF-seeded OIDC Secret if the
   secret is only available at client create time (lab pattern).
4. **Redis/Valkey:** enable chart **`valkey.enabled: true`** (dedicated,
   Immich-scoped; owner Q3 = **A**). Do **not** wait on #70 and do **not**
   invent a lab-wide shared Redis for Immich. Job-queue persistence: keep
   chart default `emptyDir` in v1 unless cutover testing shows a need for a
   small PVC.
5. **Postgres:** **dedicated CNPG Cluster** for Immich with VectorChord
   (owner Q2 = **A**). Do **not** put VectorChord on the shared multi-app
   CNPG. DB volume is local / block PVC — never NFS.
6. **Library:** **in-cluster PVC** for the full photo library (owner Q1 =
   **A**). Cutover copies `UPLOAD_LOCATION` from TrueNAS onto cluster storage;
   TrueNAS is source-of-truth only until cutover is signed off — not the
   runtime library mount. Size/StorageClass/node disk plan is implement work
   (and may need a follow-up open question if capacity is unclear).
7. **Reloader:** annotate every Secret/ConfigMap Immich mounts; namespace on
   the Reloader list.
8. **Migration:** Immich dump + `UPLOAD_LOCATION` folder restore (F6); pin
   `image.tag` to the TrueNAS Immich version at cutover; rollback to TrueNAS
   until owner signs off. Cutover is a gated step with owner go.
9. **ML:** CPU-only machine-learning workers in v1 (owner Q4 = **A**). No
   GPU node pool in v1; chart `machine-learning.enabled: true` stays on.
10. **ADR-001:** remains historical Superseded; this ADR is the cluster
    decision once Accepted.

### Owner decisions (session)

| # | Question | Answer | Date |
|---|----------|--------|------|
| 1 | Move shape | **A** — full cluster Immich (app + library in-cluster); not hybrid NFS; not stay on TrueNAS | 2026-12-09 |
| 2 | Postgres / VectorChord | **A** — dedicated CNPG `Cluster` for Immich; not shared CNPG | 2026-12-09 |
| 3 | Redis / Valkey | **A** — chart `valkey.enabled: true`; do not wait on #70 | 2026-12-09 |
| 4 | ML / GPU in v1 | **A** — CPU-only ML; no GPU pool in v1 | 2026-12-09 |

All listed open questions answered 2026-12-09. Owner **Accepted** 2026-12-09.

## Consequences

- Implement needs **in-cluster library capacity** (PVC size / StorageClass /
  node disks) and a **dedicated VectorChord CNPG** plus chart Valkey + OIDC.
- Runtime library does **not** depend on TrueNAS NFS; cutover still needs a
  one-time copy from TrueNAS and a rollback window. DB must stay off NFS.
- Mobile OAuth **requires** the `app.immich:///oauth-callback` redirect on the
  Pocket ID client.
- Smart search / ML runs on CPU in v1 (slower than GPU); GPU is a later ADR
  if needed.

## Open questions for the owner

1. **Proceed with the move into Kubernetes?** — **Answered: A** (full
   cluster Immich). See Owner decisions.
2. **Postgres for VectorChord?** — **Answered: A** (dedicated CNPG). See
   Owner decisions.
3. **Redis/Valkey?** — **Answered: A** (chart Valkey). See Owner decisions.
4. **ML workers / GPU in v1?** — **Answered: A** (CPU-only). See Owner
   decisions.

No further open questions in this ADR. Implement only after owner go
(separate from Accept).

## Test plan

k3d (and then prod cutover) via `testing-app-changes`:

1. Chart deploys; Immich web Healthy; OIDC login via Pocket ID (member /
   non-member).
2. Upload a photo to the **in-cluster** library PVC.
3. VectorChord extension present (`CREATE EXTENSION` / Immich admin healthy).
4. Chart Valkey reachable; Immich jobs progress.
5. Backup/restore drill for DB + library PVC before prod cutover.
6. Documented rollback to TrueNAS still possible until owner signs off
   cutover.
