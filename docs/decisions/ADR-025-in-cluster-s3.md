# ADR-025: In-cluster S3 object storage (Garage), on for dev, off for prod and DR

- Status: Proposed
- Date: 2026-10-30
- Deciders: Vitaly Markov
- Related: [ADR-005](ADR-005-sops-in-cluster.md) (secrets / SOPS),
  [ADR-015](ADR-015-stakater-reloader.md) (Reloader),
  [ADR-019](ADR-019-shared-platform-namespaces.md) (shared namespaces),
  [ADR-021](ADR-021-backstage-kubernetes-plugin.md) (Reloader on Backstage),
  [ADR-023](ADR-023-mailpit-k3d.md) (Mailpit resource types, k3d-only placement is **not** followed),
  `docs/hetzner-object-storage.md`, `terraform/s3.tf`.
  Follow-up: a separate ADR for Verdaccio (first consumer workload).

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
    research). Keep this mark until Accepted; do not claim it was checked
    at runtime.
- **F8. Reloader (ADR-015, ADR-021).** Chart 2.2.18, `watchGlobally: false`,
  `namespaces: ["homepage", "platform-apps"]`. Opt-in is
  `secret.reloader.stakater.com/reload` on **Deployment metadata** (not the
  pod template), same as Backstage
  (`argocd/apps/backstage/values.yaml` → `backstage.annotations`). Reloader
  is the ADR-019 Secret-read exception in `platform-apps`. Reloader does
  **not** watch namespace `garage`.
- **F9. Terraform file layout.** Mailpit (ADR-023) lives only in
  `examples/complete/mailpit.tf` and its variable must never be added to
  `terraform/`. Backstage (ADR-018/021) lives in `terraform/*.tf`, flag
  default `false` in `terraform/variables.tf`, `true` in
  `examples/complete`. Garage needs the same module on prod (flag off) and
  k3d (flag on), so it follows **Backstage**, not Mailpit placement. Resource
  *types* are still plain `kubernetes_*` (no Helm), like Mailpit.

### Garage 2.5.0 bootstrap (verified from docs and v2.5.0 source)

Checked 2026-10-30 against:

- Quick start: <https://garagehq.deuxfleurs.fr/documentation/quick-start/>
- Config: <https://garagehq.deuxfleurs.fr/documentation/reference-manual/configuration/>
- Source tag `v2.5.0`: `src/garage/server.rs` (`initial_config`),
  `src/garage/cli/structs.rs` (`ServerOpt`), `src/model/key_table.rs`
  (`Key::import`), `src/util/config.rs` (`rpc_secret` /
  `GARAGE_RPC_SECRET`)

`--default-bucket` (implies `--default-access-key`, requires `--single-node`)
reads three environment variables and, on every start:

1. **Imports a caller-supplied key** (`GARAGE_DEFAULT_ACCESS_KEY` +
   `GARAGE_DEFAULT_SECRET_KEY`) via `Key::import` if the key id is not
   already present. Docs say you may supply your own id and secret; the
   example is `GK` + 32 hex and a 64-hex secret. `Key::import` (v2.5.0)
   accepts any key id ≥ 8 characters (ASCII alnum plus `-_.`) and any
   secret ≥ 16 graphic ASCII characters. Garage's own generator (`Key::new`)
   is `GK` + 24 lowercase hex and a 64 lowercase hex secret. Terraform
   generation uses **`Key::new`**, not the docs' 32-hex example. Passed-in
   keys use `object_storage_access_key_id` /
   `object_storage_secret_access_key` (Decision 5).
2. **Creates a bucket whose name is exactly `GARAGE_DEFAULT_BUCKET`** if
   that global alias does not exist (S3 bucket-name rules). `verdaccio` is
   a valid name.
3. Grants that key **read, write, and owner** on that bucket, and sets
   `allow_create_bucket = true` on the key (`server.rs` updates
   `allow_create_bucket` when importing). That is required for this
   bootstrap path; the key can also call S3 `CreateBucket`. v1 keeps this
   (Garage sets it; do not fight it). Tightening via CLI later is optional
   and **UNVERIFIED**.
4. **Single-node requires `replication_factor = 1`** in the config file
   (`server.rs`: "Single-node mode requires replication_factor = 1").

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
Job using the same `dxflrs/garage:v2.5.0` image. That image is `FROM
scratch`: the only binary is `/garage`, there is **no shell**. Command must
be an argv list, not `sh -c`. The CLI needs `/etc/garage.toml` (or `-c`)
and the RPC secret in the environment (`GARAGE_RPC_SECRET`), same as the
server:

```text
/garage bucket create verdaccio
/garage key import --yes <key-id> <secret> -n verdaccio
/garage bucket allow --read --write --owner verdaccio --key <key-id>
```

(`bucket create` / `key import` / `bucket allow` exist in v2.5.0 CLI and
docs. Whether `bucket create` is a no-op when the bucket already exists is
**UNVERIFIED**; the Job must treat "already exists" as success.)

Admin API / CLI from a **separate** Job needs RPC reachability and
`rpc_secret`. Prefer exec of `/garage` on `garage-0` (config +
`GARAGE_RPC_SECRET` already in that container) rather than exposing an
admin Service. **UNVERIFIED** Job networking details; implement PR.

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

A. **Plain Terraform `kubernetes_*` in `terraform/object-storage.tf`.**
   **Chosen** (Backstage layout, F9). ConfigMap, Secret, StatefulSet with 2
   PVCs, Service, NetworkPolicy, all
   `count = var.object_storage_enabled ? 1 : 0` (NetworkPolicy also needs
   `network_policies_enabled`). Flag in `terraform/variables.tf` (default
   `false`); `examples/complete` sets it `true`; `terraform-dr` does not
   pass it.
   - With `--single-node` there is no need for discovery, the CRD, the
     ClusterRole or the busybox init.
   - The image is pinned by digest.
   - Resource types match Mailpit (no Helm). **Placement does not:** Mailpit
     is `examples/complete` only and must never enter `terraform/`. Garage
     must exist in the shared module so prod can keep the flag off without a
     second copy of the HCL.
   - Open question (HOLD for Vitaly): confirm this vs Mailpit-only
     placement; recommendation is `terraform/`.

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

3. **Delivery (Backstage layout):** new file `terraform/object-storage.tf`
   with plain `kubernetes_*_v1` resources, all
   `count = var.object_storage_enabled ? 1 : 0`. Namespace name in
   `locals { garage_namespace = "garage" }` and referenced as
   `local.garage_namespace` (AGENTS.md). No Helm chart and no
   features.yaml entry. Not the Mailpit `examples/complete`-only shape.

4. **Namespace:** dedicated `garage` namespace
   (`kubernetes_namespace_v1.garage`, gated, name = `local.garage_namespace`).
   It is **not** `platform-system` or `platform-apps`. Garage keys unlock
   all stored data; a Secret-read Role in a shared namespace (ADR-019
   Reloader Role in `platform-apps`) would expose them (F6). No CRDs and no
   cluster-scoped RBAC. **Verdaccio itself is not in this namespace**
   (Decision 5).

5. **Buckets and keys (v1, first consumer = Verdaccio):**
   - At first start, with **no manual step**, create one bucket and one
     access key. Primary path: Garage 2.5.0 `--default-bucket` with env
     from the Terraform variables below (fallback: the CLI Job in the
     bootstrap section). `examples/complete` can pass the bucket/key
     Verdaccio needs; when nothing is passed, defaults apply.
   - **Variables** (in `terraform/variables.tf`, wired through
     `examples/complete`):

     | Variable | Type | Default | Role |
     | --- | --- | --- | --- |
     | `object_storage_bucket` | `string` | `"verdaccio"` | `GARAGE_DEFAULT_BUCKET` and `S3_BUCKET` in `verdaccio-s3` |
     | `object_storage_access_key_id` | `string` | `null` | `GARAGE_DEFAULT_ACCESS_KEY` and `AWS_ACCESS_KEY_ID`. `null` → Terraform generates |
     | `object_storage_secret_access_key` | `string`, `sensitive = true` | `null` | `GARAGE_DEFAULT_SECRET_KEY` and `AWS_SECRET_ACCESS_KEY`. `null` → Terraform generates |

     Placeholders only (not real keys): id `GKaaaabbbbccccddddeeeeffff`,
     secret `aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa`,
     bucket `example-bucket`.
   - **Generation (when both key variables are `null`):** `random_id`
     matching Garage `Key::new` at v2.5.0
     (`src/model/key_table.rs`): access key id = `"GK"` + 24 lowercase
     hex (`byte_length = 12` → `.hex`), secret = 64 lowercase hex
     (`byte_length = 32` → `.hex`).
   - **Import format (what `--default-access-key` actually accepts):**
     `Key::import` is **looser** than `Key::new`. Verified at tag
     `v2.5.0`: key id length ≥ 8, characters ASCII alnum plus `-_.`;
     secret length ≥ 16, characters graphic ASCII (U+0021–U+007E). The
     official quick-start example (`GK` + 32 hex, 64 hex secret) is valid
     import but is **not** the `Key::new` shape. Terraform **validation
     when values are set** uses the **`Key::new` / generated** shape so
     `examples/complete` cannot pass junk that import would still accept:
     `^GK[0-9a-f]{24}$` and `^[0-9a-f]{64}$`. That is **stricter than
     import**. A `GK`+32-hex docs-style id is **rejected** by this
     validation on purpose.
   - **Cross-variable:** both key variables set together, or both left
     `null`. One set and one `null` fails plan (`check` / resource
     `precondition`; Terraform variable `validation` cannot see another
     variable).
   - The same resolved bucket and key values feed Garage env **and** the
     **one** `kubernetes_secret_v1` named `verdaccio-s3` in
     **`platform-apps`**. Secret **name** stays `verdaccio-s3` even if
     `object_storage_bucket` is not `"verdaccio"`. Created by the ADR-025
     implementation PR (HOLD: which PR; recommendation stays that PR).
     `data` switches on `var.object_storage_enabled` (in-cluster vs
     Hetzner from SOPS). Do not use two resources with opposite `count`.
     Keys: `AWS_ENDPOINT_URL`, `AWS_REGION`, `S3_BUCKET`,
     `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `S3_FORCE_PATH_STYLE`.
   - In-cluster values: `http://garage.garage.svc.cluster.local:3900`,
     `garage`, `var.object_storage_bucket`, the resolved keys, `true`.
     Path-style is required because there is no wildcard DNS.
   - RPC secret stays a separate `random_id` in the `garage` namespace
     Secret (`GARAGE_RPC_SECRET`); not these S3 variables.
   - Cross-namespace: Garage runs in `garage`; `verdaccio-s3` lives next
     to Verdaccio in `platform-apps`. Keep the Verdaccio Deployment/chart
     itself out of this ADR (later Verdaccio ADR).
   - Per-app additional buckets/keys later follow the same pattern
     (`<app>-s3` in the consumer namespace, dedicated Garage bucket + key).
   - Outputs: `object_storage_endpoint`, `object_storage_region`,
     `object_storage_bucket` (non-sensitive), and the access keys as
     `sensitive = true`.

6. **Prod (and any cluster) while `object_storage_enabled` is false:**
   external **Hetzner Object Storage**, separate bucket and key **per app**,
   values in SOPS tfvars (`terraform/terraform.enc.tfvars`). Same
   `verdaccio-s3` resource, Hetzner branch of the flag switch. This is the
   ADR-005 TF-seeded bootstrap exception, as with `backstage-github`.
   Cloudflare R2 remains an option as an off-site copy later (not v1).

7. **Config.** Non-secret `garage.toml` in a ConfigMap. **Never** put
   `rpc_secret` (or S3 keys) in that ConfigMap.

   Minimal file (v2.5.0; paths are the PVC mount points; bind addresses
   match the container ports). Verified against the configuration manual
   and `src/util/config.rs` / `server.rs` at tag `v2.5.0`:

   ```toml
   replication_factor = 1
   metadata_dir = "/var/lib/garage/meta"
   data_dir = "/var/lib/garage/data"
   db_engine = "sqlite"
   metadata_auto_snapshot_interval = "6h"
   rpc_bind_addr = "[::]:3901"
   # rpc_secret is NOT here. Inject GARAGE_RPC_SECRET from secretKeyRef.

   [s3_api]
   api_bind_addr = "[::]:3900"
   s3_region = "garage"

   [admin]
   api_bind_addr = "[::]:3903"
   ```

   - `replication_factor = 1` is mandatory with `--single-node`.
   - `db_engine = "sqlite"`. More durable on an unclean shutdown than LMDB;
     dev throughput does not matter. Postgres is **not** supported. Garage
     `db_engine` accepts `lmdb`, `sqlite`, and experimental `"fjall"` only
     (<https://garagehq.deuxfleurs.fr/documentation/reference-manual/configuration/>).
   - `metadata_auto_snapshot_interval = "6h"` (local snapshots on the
     metadata PVC; Garage keeps the two most recent).
   - **`rpc_secret`:** Terraform `random_id` with `byte_length = 32`, pass
     `.hex` (64 hex chars = 32 bytes) as env **`GARAGE_RPC_SECRET`** from
     `secretKeyRef`. The config manual lists `GARAGE_RPC_SECRET` /
     `GARAGE_RPC_SECRET_FILE` as overrides for `rpc_secret` /
     `rpc_secret_file`. Do not use the ConfigMap for this value.
   - S3 access key/secret and default bucket: env
     `GARAGE_DEFAULT_ACCESS_KEY`, `GARAGE_DEFAULT_SECRET_KEY`,
     `GARAGE_DEFAULT_BUCKET` from the same (or a sibling) Secret, not the
     ConfigMap.
   - Admin API listens in the pod so kubelet HTTP probes can hit
     `podIP:3903` (`/health`). There is **no admin Service** and no admin
     token in v1. Binding only `127.0.0.1:3903` would break probes
     (kubelet uses the pod IP).
   - No `[kubernetes_discovery]`, no `s3_web`.
   - Default config path in the image is `/etc/garage.toml` (mount the
     ConfigMap there).

8. **Storage / sizing (all variables):** StatefulSet
   `volumeClaimTemplates`, metadata **1Gi**, data **10Gi**, on the cluster
   default StorageClass (`local-path` on k3d). Resources: requests 100m /
   256Mi, memory **limit 1Gi** (**UNVERIFIED** sizing).

9. **Exposure:** ClusterIP **Service port 3900 (S3) only**. Container
   ports: 3900 (S3), 3901 (RPC, not on the Service), 3903 (admin/health,
   not on the Service). No Tailscale Ingress. Liveness and readiness
   probes: HTTP `/health` on **container port 3903**. No metrics Service
   in v1.

10. **DR:** never enabled. DR uses the **same external S3 as prod**
    (Hetzner). Do not wire `object_storage_enabled` through
    `terraform-dr/main.tf`.

11. **Metrics:** none in v1. No ServiceMonitor. Add `/metrics` on 3903 only
    when a monitoring stack exists on dev and a later change asks for it.

12. **Reloader (consumer contract, not Garage key rotation).** Any workload
    that consumes `verdaccio-s3` **must** opt in to Stakater Reloader so a
    change to that Secret restarts the pod. Convention (Backstage /
    ADR-015): annotation on **Deployment metadata**, not the pod template:

    ```yaml
    secret.reloader.stakater.com/reload: "verdaccio-s3"
    ```

    Verdaccio will run in `platform-apps`. Reloader already watches that
    namespace. The **ADR-019 Reloader exception** covers Secret
    `get`/`list`/`watch` for Reloader's SA in `platform-apps`. Do not add a
    Secret-read Role on Verdaccio's ServiceAccount. Reloader does not watch
    `garage` (see Open questions: key rotation). The Verdaccio Deployment
    itself stays out of this ADR; the annotation is a requirement of the
    consumer implement PR.

13. **NetworkPolicy** (ADR-019 §4 pattern), gated
    `count = var.object_storage_enabled && var.network_policies_enabled ? 1 : 0`:
    - Default-deny ingress in namespace `garage`.
    - Allow TCP **3900** to the Garage pod from namespace `platform-apps`
      (Verdaccio, and the aws-cli test pod). Do not open 3901 or 3903 on
      the policy.
    - `network_policies_enabled` default is `false` in `terraform/` and in
      `examples/complete`. k3d (kube-router) **enforces** NetworkPolicy;
      prod Talos + flannel **does not**. Garage is off on prod anyway.
      Enable the flag on k3d when running the NetworkPolicy test row
      (`TF_VAR_network_policies_enabled=true`). Egress stays open.

## Decisions (relayed from Vitaly 2026-10-30)

Status of this ADR remains **Proposed**. The following were relayed as
Vitaly's answers to the architect draft; they are not a status flip to
Accepted. Rationale and rejected alternatives remain in Options / Decision
above.

1. **Flag name:** `object_storage_enabled` (default `false`;
   `examples/complete` / k3d sets it `true`; prod `terraform/` and DR
   `terraform-dr/` do not enable it). Rejected alternative: `garage_enabled`.
2. **Engine:** Garage v2.5.0, single node. RustFS only if tests fail.
3. **Deployment:** plain Terraform `kubernetes_*` resources (Mailpit-like
   types), files in `terraform/` (Backstage layout), not the Helm chart /
   Argo.
4. **Namespace:** dedicated `garage` via `local.garage_namespace`
   (Secret-read Roles in shared namespaces would expose keys that unlock
   all stored data; ADR-019).
5. **Buckets and keys:** settable through Terraform variables so
   `examples/complete` can pass what Verdaccio needs; defaults when
   nothing is passed (`object_storage_bucket = "verdaccio"`, key id/secret
   `null` → generate). Automatic first start via `--default-bucket` (Job
   is fallback). One `verdaccio-s3` Secret in `platform-apps` gets the
   same resolved values. Created by the **ADR-025 implementation PR**
   (HOLD). Verdaccio workload remains a later ADR.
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
    `platform-apps`.
12. **Bucket/key variables (2026-10-30):** `object_storage_bucket`,
    `object_storage_access_key_id`, `object_storage_secret_access_key` as
    in Decision 5. Validation: `Key::new` shape when set; both key vars
    together or both null. `examples/complete` may pass Verdaccio's
    values; defaults generate.

## Open questions (HOLD — Vitaly)

### Key rotation in v1?

Facts (Garage v2.5.0 `server.rs`, Reloader watch list):

- Bootstrap import with the **same key id and a new secret** makes Garage
  **refuse to start**.
- A **deleted** key **cannot** be re-imported.
- A **new key id** creates a new key; the **old** key keeps
  read/write/owner on `verdaccio`.
- Reloader does **not** watch namespace `garage`, so changing the Garage
  Secret restarts Verdaccio (if `verdaccio-s3` is updated) but **not**
  Garage. Verdaccio can then hold a key Garage does not know. An accidental
  `random_*` replacement CrashLoops on the existing PVC.

**Recommendation:** no rotation in v1. With the 2026-10-30 variables,
changing `object_storage_access_key_id` / `object_storage_secret_access_key`
(or regenerating defaults) on a **live PVC** still hits the facts above.
v1 path = change the variables **and recreate the dev environment**
(delete `garage` namespace / PVCs, or rebuild the k3d cluster), then
apply. Do not implement keepers / checksum roll / CLI delete-old-key
until Vitaly asks for in-place rotation.

### Garage Terraform layout: `terraform/` (flag-gated, shared with prod) vs `examples/complete` only?

**Recommendation:** `terraform/` (this ADR's Decision 3). Prod and DR keep
the flag false so plans stay empty of Garage resources; k3d turns the flag
on. Mailpit-only placement would force a second copy of the HCL or leave
prod unable to enable it later without moving files.

### Which PR creates `verdaccio-s3`?

**Recommendation:** the **ADR-025 implementation PR** (one resource in
`platform-apps`, values switched by `object_storage_enabled`). The
Verdaccio ADR/implement PR owns the Deployment and Reloader annotation
only.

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
- NetworkPolicy isolation is real on k3d when the flag is on; on prod
  flannel it is documentation only, and Garage is not enabled there.

## Rollout (k3d first, prod untouched)

1. Implement on a branch. Run the test plan only on the approved k3d
   worker **`homelab-sandbox-101`** (`just` inside devbox). Cluster name is
   **`homelab-sandbox`**. Never run k3d on a Cursor cloud box.
2. **Prod plan (`terraform/`) and DR plan (`terraform-dr/`): Vitaly only.**
   Agents never `plan`/`apply` prod or DR, and never point those backends
   at k3d.
3. Merge only after Vitaly approves (merge commit). Agents never apply prod
   or DR.

## Rollback

- Set `object_storage_enabled = false` (or revert) and apply. Terraform
  removes the counted resources, including the `garage` namespace when that
  resource's count drops to 0.
- Deleting the **StatefulSet alone** does **not** delete
  `volumeClaimTemplates` PVCs (Kubernetes default retention is Retain).
  Those PVCs go away when the **namespace** is deleted (this module also
  deletes `garage`). If the namespace is kept, PVCs (and local-path data)
  remain. On k3d, `local-path` reclaim policy Delete would then drop
  hostPath data (**UNVERIFIED** for our k3d config).
- No CRD or cluster-scoped leftovers (Option A).
- `verdaccio-s3` in `platform-apps` is not in the `garage` namespace: it
  stays until that Secret resource is destroyed or its data is switched to
  Hetzner.

## Test plan (nothing run yet)

**Evidence format for every row when it is executed:** git commit SHA,
machine hostname, cluster name (`homelab-sandbox`), exact commands, and
output with secrets redacted. This docs-only change does not claim any row
was tested.

**Where:** k3d only on the approved worker **`homelab-sandbox-101`**. That
string is the `just provision` **env** argument (Tailscale DNS suffix), not
the cluster name. Cluster name is **`homelab-sandbox`**
(`K3D_CLUSTER_NAME`, default in `examples/complete/justfile`). Never cloud
agent VMs.

**`just provision`:** `just provision homelab-sandbox-101`. The recipe
overwrites `TF_CLI_ARGS` to `-var=env=…` only; extra `-var` on the `just`
command are **dropped**. For flag-off rows use
`TF_VAR_object_storage_enabled=false` (and
`TF_VAR_network_policies_enabled=true` when testing NetworkPolicy). Do not
pass extra `-var` through `just`.

**Prod / DR plans:** Vitaly only, on his machine, against the real
`terraform/` and `terraform-dr/` backends. Agents never apply prod or DR.

**`just destroy`:** agents must not run it without Vitaly's permission.
Row 15 describes the expected behaviour only.

| # | Check | Expected | Status |
|---|-------|----------|--------|
| 1 | `terraform fmt -check` + `validate` (terraform/, terraform-dr/, examples/complete/) | clean | Not run |
| 2 | Prod plan (`terraform/`). **Vitaly only** | No Garage resources / no changes from this flag | Not run |
| 3 | DR plan (`terraform-dr/`). **Vitaly only** | No Garage resources / no changes from this flag | Not run |
| 4 | Defaults path: `examples/complete` plan, object_storage on, key vars unset | Garage resources; bucket name `verdaccio`; keys generated (`GK`+24 hex / 64 hex); `verdaccio-s3` in platform-apps has the same resolved values (do not print secrets) | Not run |
| 5 | Flag off: `TF_VAR_object_storage_enabled=false` (key vars ignored) | **creates nothing** in-cluster for Garage (no namespace/STS/Service, no `GARAGE_DEFAULT_*` Secret). `verdaccio-s3` Hetzner branch is HOLD/PR-ownership; this row is about Garage | Not run |
| 6 | `just provision homelab-sandbox-101` (once) | apply OK, `garage-0` Ready | Not run |
| 7 | `kubectl -n garage exec garage-0 -- /garage status` then `-- /garage bucket list` and `-- /garage key list` (no `sh`; config at `/etc/garage.toml`; `GARAGE_RPC_SECRET` already in the pod env) | one healthy node; bucket **`verdaccio`** and its key exist after the **first apply**, no manual CLI | Not run |
| 8 | Client: digest-pinned **aws-cli pod in `platform-apps`** (envFrom `verdaccio-s3`), or a port-forward if that pod is not ready yet. `aws s3 cp` put + get on `s3://verdaccio/` using `AWS_ENDPOINT_URL` | round-trip OK, path-style. In-cluster DNS also exercises NetworkPolicy when that flag is on | Not run |
| 9 | Delete `garage-0`, wait Ready, read the object again | object survives; `verdaccio` bucket and the same key still valid | Not run |
| 10 | Second `terraform apply` with no tf changes | idempotent, no recreate loop | Not run |
| 11 | `kubectl get crd \| grep garage`, `kubectl get clusterrole \| grep garage` | nothing | Not run |
| 12 | `TF_VAR_object_storage_enabled=false` then apply on the sandbox | garage namespace gone | Not run |
| 13 | After row 12: `kubectl get pvc -A \| grep garage` (and local-path hostPath if still present) | no PV leftovers (or leftovers documented if Retain + namespace not fully deleted) | Not run |
| 14 | Image: `kubectl -n garage get pod garage-0 -o jsonpath='{.status.containerStatuses[0].imageID}'` on the node's architecture | digest matches the pin in Decision 2 | Not run |
| 15 | Full `just destroy` (describe only; **do not run** without Vitaly's permission) | must not hang; cluster and TF state for the sandbox tear down | Not run |
| 16 | Change `verdaccio-s3` in `platform-apps` (when a consumer Deployment with the Reloader annotation exists) | Reloader restarts that pod | Not run |
| 17 | Wrong-secret negative test: aws-cli with a deliberately bad `AWS_SECRET_ACCESS_KEY` against the same endpoint | access denied; Garage stays Ready | Not run |
| 18 | NetworkPolicy: `TF_VAR_network_policies_enabled=true`. Put/get from the platform-apps aws-cli pod; curl 3900 from a pod in another namespace (e.g. `default`) | allowed from platform-apps; denied from the other namespace. Prod flannel note: not evidence | Not run |
| 19 | Explicit variables path: `TF_VAR_object_storage_bucket=example-bucket`, `TF_VAR_object_storage_access_key_id=GKaaaabbbbccccddddeeeeffff`, `TF_VAR_object_storage_secret_access_key` = 64 × `a` (placeholder). Compare Secret data to the vars **without printing** (e.g. `sha256sum` of decoded keys vs local hashes) | Garage bucket `example-bucket`; `verdaccio-s3` `S3_BUCKET` / access key id / secret match the vars | Not run |
| 20 | Invalid key format at plan: e.g. `TF_VAR_object_storage_access_key_id=not-a-key` and a valid-length fake secret, or only one of the two key vars set | `terraform plan` fails validation / precondition; no apply | Not run |
| 21 | Both key vars `null` vs both set (row 4 vs 19) | generation vs passthrough; never mix | Not run |
