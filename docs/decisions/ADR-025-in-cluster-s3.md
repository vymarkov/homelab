# ADR-025: In-cluster S3 object storage (Garage), on for dev, off for prod and DR

- Status: Proposed
- Date: 2026-10-30
- Deciders: Vitaly Markov
- Related: [ADR-005](ADR-005-sops-in-cluster.md) (secrets / SOPS),
  [ADR-015](ADR-015-stakater-reloader.md) (Reloader),
  [ADR-019](ADR-019-shared-platform-namespaces.md) (shared namespaces),
  [ADR-021](ADR-021-backstage-kubernetes-plugin.md) (Reloader on Backstage),
  [ADR-023](ADR-023-mailpit-k3d.md) (Mailpit, k3d-only component),
  `docs/hetzner-object-storage.md`, `terraform/s3.tf`.
  Follow-up: a separate ADR for Verdaccio (first consumer).

> Numbering: ADR-025 is the next number after ADR-023 on `master` and ADR-024
> (open in [PR #60](https://github.com/vymarkov/k8s-homelab/pull/60)). The
> gaps 016/017/020 are not reused (020 is informally held for Headlamp). No
> other open PR title or files used 025 when this document was filed.

## Context

Some platform apps need an S3-compatible bucket. The first one is Verdaccio,
in a later ADR. Today the only S3 is external Hetzner Object Storage, used
for backups (`argocd_backup_s3_*`, `postgresql_backup_s3_*`,
`terraform/s3.tf` validation object). The k3d sandbox (`examples/complete`)
has no S3 at all. `argocd_backup_enabled = false` there, so any S3 consumer
fails on dev, or each dev needs real Hetzner keys.

Requirement (Vitaly): deploy our own S3 store inside the k8s cluster. It is
**on by default for dev** (`examples/complete` / k3d) and **off by default
for prod**.

### Findings

- **F1. Flag convention (AGENTS.md).** Each component gets
  `<component>_enabled` (bool, default `false`) in `terraform/variables.tf`,
  and every resource is gated with `count`. `examples/complete/variables.tf`
  sets the default to `true` and passes it to `module "k8s"` (same pattern as
  `backstage_enabled` and `coder_enabled`). `terraform-dr/main.tf` passes a
  flag only when DR should take part. So "on for dev, off for prod and DR"
  is just that convention.
- **F2. `argocd/config/features.yaml` is global** (ADR-023). There is no
  per-environment switch. A component that must differ per environment has
  to be a Terraform resource, not a features.yaml entry.
- **F3. Name clash.** `terraform/s3.tf` already holds
  `s3_validation_enabled` (default `true`, Hetzner validation object), and
  `providers.tf` has one `provider "aws"` bound to `argocd_backup_s3_*`. A
  new `s3_enabled` would be easy to confuse with both.
- **F4. Garage v2.5.0** (released 2026-10-24; checked 2026-10-30):
  - Image `dxflrs/garage:v2.5.0` is multi-arch (amd64, arm64, arm, 386),
    digest `sha256:677e5b758e4425a325b811c425c026bf35a4bf42f7ddbaa773de3f4fd779a5a5`.
  - The chart's default image `dxflrs/amd64_garage` is amd64-only.
  - Since v2.3.0, `garage server --single-node --default-bucket` sets up a
    one-node layout (replication factor 1). With `GARAGE_DEFAULT_ACCESS_KEY`,
    `GARAGE_DEFAULT_SECRET_KEY` and `GARAGE_DEFAULT_BUCKET` set, it also
    creates one key and one bucket. See **Garage 2.5.0 bootstrap (verified)**
    below. No CLI or Admin API bootstrap is needed for that first bucket.
  - The v2.5.0 upgrade notes say v2.5.0 cannot be downgraded, and that
    bucket-lifecycle endpoints now need owner-permission keys.
- **F5. Official Helm chart** (`script/helm/garage`, chart 0.10.4,
  appVersion v2.5.0):
  - It is published only in the Garage git repo. There is no Helm HTTP repo
    and no OCI registry. The Artifact Hub chart
    `wittdennis/charts-derwitt-dev` is third-party.
  - Its defaults are 3 replicas, `replicationFactor: "3"`, `dbEngine: lmdb`,
    and 100Mi meta and data PVCs (from `volumeClaimTemplates`).
  - It always renders `[kubernetes_discovery]`. By default it creates a
    **ClusterRole that can create CRDs**, and the pod creates CRD
    `garagenodes.deuxfleurs.fr` at runtime. Helm does not remove that CRD.
  - The RPC Secret is kept through Helm `lookup`. That works for Terraform
    `helm_release`. Under Argo CD (`helm template`) `lookup` returns nothing,
    so the RPC secret would be regenerated on every render (inferred from
    Helm/Argo behaviour; not tested).
  - It uses `busybox:stable` as an unpinned init image.
  - Our Terraform helm releases use only HTTP chart repos (provider
    hashicorp/helm 3.1.1, `registries = []`). The ApplicationSet helm mode
    supports only `chartRepo` + `chart`.
- **F6. ADR-019** says shared namespaces have no runtime Secret isolation, so
  an app whose Secrets must stay hidden gets its own namespace. Garage holds
  every bucket's data, and its keys grant access to all of it. Secret-read
  Roles in a shared namespace would expose those keys.
- **F7. Engine landscape (2026-10):**
  - MinIO community edition is archived, and its images are no longer on
    Docker Hub.
  - RustFS (Apache-2.0) reached 1.0.x in 2026 (image `rustfs/rustfs:1.0.4`,
    2026-10-25).
  - SeaweedFS has several components to run.
  - Ceph/Rook is far too heavy for a homelab.
  - Garage is AGPL-3.0, Rust, light (about 0.5–1 GiB RAM), and has no S3
    versioning or Object Lock (**UNVERIFIED** for v2.5.0; from earlier
    research).
- **F8. Reloader (ADR-015, ADR-021).** Chart 2.2.18, `watchGlobally: false`,
  `namespaces: ["homepage", "platform-apps"]`. Opt-in is
  `secret.reloader.stakater.com/reload` on **Deployment metadata** (not the
  pod template), same as Backstage
  (`argocd/apps/backstage/values.yaml` → `backstage.annotations`). Reloader
  is the ADR-019 Secret-read exception in `platform-apps`.

### Garage 2.5.0 bootstrap (verified from docs and v2.5.0 source)

Checked 2026-10-30 against:

- Quick start: <https://garagehq.deuxfleurs.fr/documentation/quick-start/>
- Config: <https://garagehq.deuxfleurs.fr/documentation/reference-manual/configuration/>
- Source tag `v2.5.0`: `src/garage/server.rs` (`initial_config`),
  `src/garage/cli/structs.rs` (`ServerOpt`), `src/model/key_table.rs`
  (`Key::import`)

`--default-bucket` (implies `--default-access-key`, requires `--single-node`)
reads three environment variables and, on every start:

1. **Imports a caller-supplied key** (`GARAGE_DEFAULT_ACCESS_KEY` +
   `GARAGE_DEFAULT_SECRET_KEY`) via `Key::import` if the key id is not
   already present. Docs say you may supply your own id and secret; the
   example is `GK` + 32 hex and a 64-hex secret. `Key::import` (v2.5.0)
   accepts any key id ≥ 8 characters (ASCII alnum plus `-_.`) and any
   secret ≥ 16 graphic ASCII characters. Garage's own generator is `GK` +
   24 hex / 64 hex secret. Implement should match the documented example
   (`GK` + 32 hex, 64 hex secret) via the Terraform random provider.
2. **Creates a bucket whose name is exactly `GARAGE_DEFAULT_BUCKET`** if
   that global alias does not exist (S3 bucket-name rules). `verdaccio` is
   a valid name.
3. Grants that key **read, write, and owner** on that bucket, and sets
   `allow_create_bucket` on the key.

If the key already exists with the **same** secret, startup continues. If
the key exists with a **different** secret, or was deleted, the process
exits with an error. Bucket create is skipped when the alias already
exists; permissions are still applied. Restart with unchanged env is
therefore intended to be idempotent (**UNVERIFIED** in our cluster; covered
by the test plan).

This mode creates **one** bucket and **one** key. Extra buckets later need
CLI / a Job (option ii).

**Fallback (only if bootstrap cannot name the bucket or import a fixed
key — it can, per the source above):** a small idempotent Terraform-triggered
Job using the same `dxflrs/garage:v2.5.0` image and the `garage` CLI:

```text
garage bucket create verdaccio
garage key import --yes <key-id> <secret> -n verdaccio
garage bucket allow --read --write --owner verdaccio --key <key-id>
```

(`bucket create` / `key import` / `bucket allow` exist in v2.5.0 CLI and
docs. Whether `bucket create` is a no-op when the bucket already exists is
**UNVERIFIED**; the Job must treat "already exists" as success.)

Admin API / CLI from a **separate** Job needs RPC reachability and
`rpc_secret`. Prefer exec/CLI against the running `garage-0` layout rather
than exposing the admin Service. **UNVERIFIED** Job networking details;
implement PR.

## Options

### Engine

1. **Garage v2.5.0, single node.** **Chosen.** Small, a single binary, a
   mature single-node mode with a built-in default key and bucket (F4), and
   active upstream. AGPL is fine for running it unmodified inside our own
   cluster.
2. RustFS 1.0.x. Rejected for now. It is newer, its 1.0 line is weeks old,
   and there is less operational history. It is the fallback if Garage fails
   the test plan.
3. SeaweedFS. Rejected: too many moving parts (master, volume, filer, s3).
4. MinIO community. Rejected: archived, no maintained images (F7).
5. Ceph/Rook. Rejected: resource cost.
6. No in-cluster S3; every env uses Hetzner. Rejected for dev: it needs
   real keys and money for a disposable sandbox. It is **kept** as the prod
   path (see Decision 6).

### Delivery

A. **Plain Terraform `kubernetes_*` resources**: ConfigMap, Secret,
   StatefulSet with 2 PVCs, Service, all gated by `count`. **Chosen.** This
   follows the ADR-023 Mailpit precedent.
   - With `--single-node` there is no need for discovery, the CRD, the
     ClusterRole or the busybox init.
   - The image is pinned by digest.
   - It is roughly 150 lines of HCL.

B. Vendor the official chart 0.10.4 into the repo and use a local-path
   `helm_release` with `singleNode: true`, `noClusterRole: true`,
   `kubernetesSkipCrd: true` and the multi-arch image. Rejected for now. It
   brings a vendored chart (new to the repo), a CRD (still created at
   runtime unless discovery is removed) and RBAC we do not need. Use it if
   we ever go multi-node.

C. Third-party Artifact Hub chart. Rejected: unofficial, an extra
   supply-chain hop.

D. Argo CD Application from the Garage git repo. Rejected:
   - `features.yaml` is global (F2), so dev-only is impossible.
   - The ApplicationSet has no git-chart mode.
   - `lookup` breaks the RPC secret (F5).

### Bucket and key provisioning

- **(i) Named `verdaccio` bucket and TF-generated key through
  `GARAGE_DEFAULT_*` env** (`GARAGE_DEFAULT_BUCKET=verdaccio`). **Chosen for
  v1.** No Job, no Admin API token. Idempotent across restarts when the same
  key id/secret stay in the Secret (**UNVERIFIED** on our cluster; check in
  the test plan). Architect draft used a generic `default` bucket; Vitaly
  changed this to a dedicated `verdaccio` bucket and key at deploy time.
- (ii) A one-shot Kubernetes Job running `garage bucket create` /
  `garage key import` / `garage bucket allow` (see bootstrap fallback
  above). Used only if tests show `--default-bucket` cannot keep a chosen
  name or a Terraform-generated key. Also the pattern for **additional**
  per-app buckets later (`var.object_storage_buckets`).
- (iii) Terraform `aws` provider or a community Garage provider. Rejected.
  Terraform runs outside the cluster and the ClusterIP endpoint is not
  reachable at plan time on greenfield; that would need a port-forward.
- (iv) A third-party Garage operator. Rejected: not worth adding another
  operator.

## Decision

1. **Flag `object_storage_enabled`** (bool, default `false`) in
   `terraform/variables.tf`. The name is engine-neutral and does not clash
   with `s3_validation_enabled` or the `*_backup_s3_*` vars (F3).
   - `examples/complete/variables.tf` (k3d) sets the default to `true` and
     passes it to `module "k8s"`.
   - `terraform/` (prod) does **not** enable it.
   - `terraform-dr/main.tf` does **not** pass it, so DR stays `false`.
   - Turning it on in prod later means an explicit tfvars change and a new
     review.

2. **Engine:** Garage `dxflrs/garage:v2.5.0@sha256:677e5b75…a5a5`, run as
   `/garage server --single-node --default-bucket`. Bumps are explicit PRs,
   and each one reads the upgrade notes, because there is no downgrade (F4).
   RustFS 1.0.x is the fallback only if the test plan fails.

3. **Delivery:** a new file `terraform/object-storage.tf` with plain
   `kubernetes_*_v1` resources, all
   `count = var.object_storage_enabled ? 1 : 0`. No Helm chart and no
   features.yaml entry (Mailpit / ADR-023 shape).

4. **Namespace:** a dedicated `garage` namespace
   (`kubernetes_namespace_v1.garage`, gated). It is **not**
   `platform-system` or `platform-apps`. Garage keys unlock all stored
   data; a Secret-read Role in a shared namespace (ADR-019 Reloader Role in
   `platform-apps`) would expose them (F6). No CRDs and no cluster-scoped
   RBAC. **Verdaccio itself is not in this namespace** (Decision 5).

5. **Buckets and keys (v1, first consumer = Verdaccio):**
   - At first start, with **no manual step**, create a dedicated bucket
     named **`verdaccio`** and a dedicated access key. Primary path: Garage
     2.5.0 `--default-bucket` with `GARAGE_DEFAULT_BUCKET=verdaccio` and
     Terraform-generated `GARAGE_DEFAULT_ACCESS_KEY` /
     `GARAGE_DEFAULT_SECRET_KEY` (verified capable; see bootstrap section).
     Fallback: the CLI Job in that same section.
   - Keys are generated by Terraform (`random` provider) and stored in a
     Secret in the **`garage`** namespace (RPC secret plus the S3 key
     material Garage consumes).
   - **Consumer Secret contract** (same whether the backend is in-cluster
     or external Hetzner): Kubernetes Secret **`<app>-s3`**. For Verdaccio:
     **`verdaccio-s3` in namespace `platform-apps`** (Verdaccio will be
     deployed there, not in its own namespace — Vitaly 2026-10-30). Keys:
     `AWS_ENDPOINT_URL`, `AWS_REGION`, `S3_BUCKET`, `AWS_ACCESS_KEY_ID`,
     `AWS_SECRET_ACCESS_KEY`, `S3_FORCE_PATH_STYLE`.
   - In-cluster values: `http://garage.garage.svc.cluster.local:3900`,
     `garage`, bucket `verdaccio`, the TF-generated keys, `true`. Path-style
     is required because there is no wildcard DNS.
   - Terraform that creates `verdaccio-s3` **must create it in
     `platform-apps`** (cross-namespace: Garage runs in `garage`, the
     consumer Secret lives next to Verdaccio). The Secret need not exist
     until the Verdaccio ADR/implement PR, but **bucket and key creation
     belong to this ADR**. Keep the Verdaccio Deployment/chart itself out
     of this ADR.
   - Per-app additional buckets/keys later follow the same pattern
     (`<app>-s3` in the consumer namespace, dedicated Garage bucket + key).
   - This ADR defines the contract, Garage resources, and the `verdaccio`
     bucket/key. Outputs:
     `object_storage_endpoint`, `object_storage_region`,
     `object_storage_bucket` (non-sensitive), and the access keys as
     `sensitive = true`, so consumer wiring can fill `verdaccio-s3`.

6. **Prod (and any cluster) while `object_storage_enabled` is false:**
   external **Hetzner Object Storage**, separate bucket and key **per app**,
   values in SOPS tfvars (`terraform/terraform.enc.tfvars`). Same
   `verdaccio-s3` / `<app>-s3` contract. This is the ADR-005 TF-seeded
   bootstrap exception, as with `backstage-github`. Cloudflare R2 remains an
   option as an off-site copy later (not v1).

7. **Config** (`garage.toml` in a ConfigMap):
   - `db_engine = "sqlite"`. More durable on an unclean shutdown than LMDB
     (chart comment: "use sqlite to prioritize durability"); dev throughput
     does not matter.
   - Postgres is **not** supported. Garage `db_engine` accepts `lmdb`,
     `sqlite`, and experimental `fjall` only
     (<https://garagehq.deuxfleurs.fr/documentation/reference-manual/configuration/>;
     table values are `"lmdb"`, `"sqlite"`, `"fjall"`).
   - `metadata_auto_snapshot_interval = "6h"` (local snapshots on the
     metadata PVC; Garage keeps the two most recent).
   - `s3_region = "garage"`.
   - `rpc_secret` comes from a Terraform `random_id` stored in a Secret.
   - The admin API listens on the pod only. There is no admin Service and
     no admin token in v1.
   - No `[kubernetes_discovery]`, no `s3_web`.

8. **Storage / sizing (all variables):** StatefulSet
   `volumeClaimTemplates`, metadata **1Gi**, data **10Gi**, on the cluster
   default StorageClass (`local-path` on k3d). Resources: requests 100m /
   256Mi, memory **limit 1Gi** (**UNVERIFIED** sizing).

9. **Exposure:** ClusterIP only, ports 3900 (S3) and 3903 (admin, health,
   metrics); no Tailscale Ingress. Liveness and readiness probes use
   `/health` on 3903.

10. **DR:** never enabled. DR uses the **same external S3 as prod**
    (Hetzner). Do not wire `object_storage_enabled` through
    `terraform-dr/main.tf`.

11. **Metrics:** none in v1. No ServiceMonitor. Add `/metrics` on 3903 only
    when a monitoring stack exists on dev and a later change asks for it.

12. **Reloader / key rotation (consumer contract).** Any workload that
    consumes an `<app>-s3` Secret **must** opt in to Stakater Reloader so a
    key rotation restarts the pod. Convention (Backstage / ADR-015):
    annotation on **Deployment metadata**, not the pod template:

    ```yaml
    secret.reloader.stakater.com/reload: "verdaccio-s3"
    ```

    Verdaccio will run in `platform-apps`. Reloader already watches that
    namespace (`reloader.namespaces` includes `platform-apps`). The
    **ADR-019 Reloader exception** (Secret `get`/`list`/`watch` Role bound
    to Reloader's SA in `platform-apps`, not to the app SA) covers this
    restart-on-Secret-change requirement. Do not add a Secret-read Role on
    Verdaccio's ServiceAccount. Reloader does not roll a pod that started
    with objects that never change; rotation relies on Reloader, not
    `kubectl rollout restart` (ADR-021). The Verdaccio Deployment itself
    stays out of this ADR; the annotation is a requirement of the consumer
    implement PR.

## Decisions (accepted by Vitaly, 2026-10-30)

Open questions from the architect draft, recorded as accepted. Rationale
and rejected alternatives remain in Options / Decision above.

1. **Flag name:** `object_storage_enabled` (default `false`;
   `examples/complete` / k3d sets it `true`; prod `terraform/` and DR
   `terraform-dr/` do not enable it). Rejected alternative: `garage_enabled`.
2. **Engine:** Garage v2.5.0, single node. RustFS only if tests fail.
3. **Deployment:** plain Terraform `kubernetes_*` resources (like Mailpit),
   not the Helm chart / Argo.
4. **Namespace:** dedicated `garage` (Secret-read Roles in shared
   namespaces would expose keys that unlock all stored data; ADR-019).
5. **Buckets and keys:** dedicated bucket `verdaccio` with its own access
   key at deploy time (not a generic `default` bucket). Automatic first
   start via `--default-bucket` if it can name the bucket and import a
   TF-generated key (it can; Job is fallback). Same `<app>-s3` contract;
   `verdaccio-s3` in `platform-apps`. Per-app extras later follow the same
   pattern. Verdaccio consumer implementation remains a later ADR.
6. **Prod while the flag is off:** external Hetzner Object Storage,
   separate bucket and key per app, values in SOPS tfvars, same Secret
   contract.
7. **Metadata store:** sqlite with `metadata_auto_snapshot_interval = "6h"`.
   Postgres is not supported by Garage. Off-cluster backup of metadata
   snapshots was **declined**; no metadata-backup CronJob.
8. **Sizing:** 1Gi metadata, 10Gi data, memory limit 1Gi, all as variables.
9. **DR:** never enabled; DR uses the same external S3 as prod.
10. **Metrics:** none in v1.
11. **Reloader:** Verdaccio Deployment in `platform-apps` must carry
    `secret.reloader.stakater.com/reload: "verdaccio-s3"` (Backstage
    convention). Covered by the existing ADR-019 Reloader exception in
    `platform-apps`. Terraform creates `verdaccio-s3` in `platform-apps`.

## Consequences

- Dev (k3d `examples/complete`) gets working S3 with zero Hetzner secrets.
  Prod and DR plans are unchanged (the flag defaults to false and DR does
  not wire it).
- Prod consumers use external S3 through the same Secret contract, so app
  manifests are identical across environments.
- Data stored on in-cluster Garage is lost when the cluster or PVC is
  deleted. That is acceptable: the flag is on only in dev by default.
- Single node, no replication: a pod or node loss means downtime. Losing
  the `local-path` disk means data loss. Fine on dev only.
- **Sqlite metadata lives on the metadata PVC with local snapshots only**
  (`metadata_auto_snapshot_interval = "6h"`, two snapshots retained by
  Garage). There is no off-cluster metadata backup. Losing the PVC loses
  the object index (data is only as durable as the PVC). Acceptable because
  this is enabled only in dev by default.
- Generated keys sit in Terraform state, which is normal for TF-seeded
  Secrets here. The state backend is already treated as secret.
- AGPL-3.0: fine unmodified and internal; do not patch it and offer it to
  third parties without publishing the source.
- No S3 versioning or Object Lock (**UNVERIFIED**). Consumers must not rely
  on them.
- Reloader in `platform-apps` can list every Secret there (accepted chart
  Role, ADR-015 Decision 6 / ADR-019). `verdaccio-s3` is in that blast
  radius, same as `backstage-github`. Garage keys in the `garage` namespace
  are not.

## Rollout (k3d first, prod untouched)

1. Implement on a branch and run the test plan on `homelab-sandbox` /
   `homelab-sandbox-101` only (`just` inside devbox).
2. Show the prod plan and the DR plan; both must report **no changes**.
3. Merge only after Vitaly approves (merge commit). Agents never apply prod
   or DR.

## Rollback

- Set `object_storage_enabled = false` (or revert). Terraform deletes the
  namespace and StatefulSet.
- PVCs from `volumeClaimTemplates` are deleted together with the namespace.
  On k3d `local-path` the hostPath data is reclaimed too (reclaim policy
  Delete, **UNVERIFIED** for our k3d config).
- No CRD or cluster-scoped leftovers (Option A).
- `verdaccio-s3` in `platform-apps` is a separate object: destroy it with
  the consumer/flag wiring, not by deleting the `garage` namespace.

## Test plan (k3d `homelab-sandbox-101` only; nothing run yet)

This ADR does not claim any of these were tested.

| # | Check | Expected | Status |
|---|-------|----------|--------|
| 1 | `terraform fmt -check` + `validate` (terraform/, terraform-dr/, examples/complete/) | clean | Not run |
| 2 | Prod plan (`terraform/`) | No changes | Not run |
| 3 | DR plan (`terraform-dr/`) | No changes | Not run |
| 4 | `examples/complete` plan, default | namespace, ConfigMap, Secrets, StatefulSet, Service added | Not run |
| 5 | `examples/complete` plan with `-var=object_storage_enabled=false` | no Garage resources | Not run |
| 6 | `just provision homelab-sandbox-101` (once) | apply OK, pod Ready | Not run |
| 7 | `kubectl -n garage exec garage-0 -- /garage status` / `bucket list` / `key list` | one healthy node; bucket **`verdaccio`** and its key exist after the **first apply**, no manual CLI | Not run |
| 8 | aws-cli (or equivalent) with that key: `aws --endpoint-url http://garage.garage.svc.cluster.local:3900 s3 cp` put + get on `s3://verdaccio/` | round-trip OK, path-style | Not run |
| 9 | Delete `garage-0`, wait Ready, read the object again | object survives; `verdaccio` bucket and the same key still valid (idempotent `--default-bucket`) | Not run |
| 10 | Second `terraform apply` with no tf changes | idempotent, no recreate loop | Not run |
| 11 | `kubectl get crd \| grep garage`, `kubectl get clusterrole \| grep garage` | nothing | Not run |
| 12 | Flip the flag to false, apply on the sandbox | garage namespace and PVCs gone | Not run |
| 13 | When Verdaccio exists: change `verdaccio-s3` in `platform-apps`, watch the Deployment | Reloader restarts the pod (annotation on Deployment metadata; ADR-015/019). Not run in this docs-only PR | Not run |
