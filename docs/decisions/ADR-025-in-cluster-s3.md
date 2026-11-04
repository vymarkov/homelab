# ADR-025: In-cluster S3 object storage (Garage), on for dev, off for prod and DR

- Status: Proposed
- Date: 2026-10-30
- Deciders: Vitaly Markov
- Related: [ADR-005](ADR-005-sops-in-cluster.md) (secrets / SOPS),
  [ADR-015](ADR-015-stakater-reloader.md) (Reloader does not watch `garage`),
  [ADR-019](ADR-019-shared-platform-namespaces.md) (shared namespaces),
  [ADR-023](ADR-023-mailpit-k3d.md) (Mailpit k3d-only placement is **not** followed),
  `docs/hetzner-object-storage.md`, `terraform/s3.tf`.
  Follow-up: **ADR-026** (Verdaccio): `verdaccio-s3`, Reloader annotation,
  Hetzner values, secret-change restart test. Those are **out of scope**
  here (Vitaly option B, 2026-10-30).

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
  and every resource is gated with `count`. For Garage, `examples/complete`
  hardcodes `object_storage_enabled = true` on `module "k8s"` (no wrapper
  variable; k3d always on). Other apps may still use a wrapper default
  `true` (`backstage_enabled`, `coder_enabled`). `examples/disaster-recovery/main.tf`
  passes a flag only when DR should take part. So "on for dev, off for
  prod and DR" is that convention.
- **F2. `argocd/config/features.yaml` is global unless a profile overlay
  sets `enabled`** (ADR-023, amended ADR-026). A component that must differ
  per environment in *values* still has to be Terraform; on/off can now be
  a `features.<profile>.yaml` overlay.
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
- **F5. Official Helm chart evaluated and rejected** (`script/helm/garage`
  at Garage tag `v2.5.0`, chart **0.10.4**, appVersion **v2.5.0**; checked
  2026-10-30 against `git.deuxfleurs.fr/Deuxfleurs/garage`):
  - No official Helm HTTP repo and no official OCI. Install docs are
    `git clone` then `helm install ./garage`. hashicorp/helm 3.1.1 has no
    git chart source (`chart` is a name, a local path, or a `.tgz` URL).
    This repo's `helm` provider uses `registries = []`. The ApplicationSet
    helm mode supports only `chartRepo` + `chart`.
  - Defaults: 3 replicas, `replicationFactor: "3"`, `dbEngine: lmdb`,
    100Mi PVCs, image `dxflrs/amd64_garage` (amd64-only), unpinned
    `busybox:stable` init, Service ports **3900 and 3902**.
  - `garage.singleNode` hard-codes args to `server --single-node` only.
    Values `command`/`args` are **not wired**. Without `--default-bucket`,
    `GARAGE_DEFAULT_*` env does nothing (v2.5.0 `structs.rs` / `server.rs`).
  - Default ClusterRole can create CRDs; the pod creates
    `garagenodes.deuxfleurs.fr`. `[kubernetes_discovery]` is always in the
    default ConfigMap. `noClusterRole` / `kubernetesSkipCrd` do not remove
    discovery from toml.
  - RPC Secret uses Helm `lookup` and Secret key `rpcSecret`, not
    `GARAGE_RPC_SECRET`.
  - **Rejected** as the install path (Vitaly 2026-10-30): we keep **our
    own** chart in this repo (Decision 3). The **binary we run** stays
    AGPL-3.0 unmodified.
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
  - Garage is AGPL-3.0, Rust, and light: idle single-node
    `kubectl top` **7Mi** against request **256Mi** / limit **1Gi**
    (**verified on k3d 2026-10-30**; idle-only, no load test). No S3
    versioning or Object Lock (**UNVERIFIED** for v2.5.0; from earlier
    research).
- **F8. Reloader** does **not** watch namespace `garage` (ADR-015:
  `namespaces: ["homepage", "platform-apps"]`). Consumer Reloader
  (`verdaccio-s3`) is **ADR-026**, not this ADR.
- **F9. Terraform file layout.** Mailpit (ADR-023) lives only in
  `examples/complete/mailpit.tf` and its variable must never be added to
  `terraform/`. Backstage (ADR-018/021) lives in `terraform/*.tf`, flag
  default `false` in `terraform/variables.tf`, `true` in
  `examples/complete`. Garage needs the same module on prod (flag off) and
  k3d (flag on), so it follows **Backstage**, not Mailpit placement.
  **Install type (Vitaly 2026-10-30):** Terraform `helm_release` of **our**
  chart (local path), not Mailpit-style `kubernetes_*` and not Argo.
  **Chart path (decided 2026-10-30):** `helm/charts/garage` at the repo
  root (not `terraform/charts/garage`). That directory **does not exist
  yet**. Every current `helm_release` uses an HTTP/OCI `repository`.
  hashicorp/helm 3.1.1 accepts a local `chart` path. Wrapper roots
  (`examples/disaster-recovery/main.tf` `source = "../../terraform"`;
  `examples/complete/main.tf` `source = "../../terraform"`) still have
  `path.module` as the `terraform/` module directory, so every local
  chart is `chart = "${path.module}/../helm/charts/<name>"` (Garage:
  `…/garage`).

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
   generation **mirrors `Key::new`** (same id/secret shape), not the docs'
   32-hex example. Passed-in keys use `object_storage_access_key_id` /
   `object_storage_secret_access_key` (Decision 5).
2. **Creates a bucket whose name is exactly `GARAGE_DEFAULT_BUCKET`** if
   that global alias does not exist (S3 bucket-name rules). Default name
   is `default`; `verdaccio` is valid when a caller passes it.
3. Grants that key **read, write, and owner** on that bucket, and sets
   `allow_create_bucket = true` on the key (`server.rs` updates
   `allow_create_bucket` when importing). That is **set by Garage on
   import**; the key can also call S3 `CreateBucket`. v1 keeps this (do
   not fight it).
4. **Single-node requires `replication_factor = 1`** in the config file
   (`server.rs`: "Single-node mode requires replication_factor = 1").

If the key already exists with the **same** secret, startup continues. If
the key exists with a **different** secret, or was deleted, the process
exits with an error. Bucket create is skipped when the alias already
exists; permissions are still applied. Restart with unchanged env is
therefore intended to be idempotent (**verified on k3d 2026-10-30**:
pod delete keeps bucket, key, and object; row 9).

This mode creates **one** bucket and **one** key. If row 7 fails, a later
change adds a CLI Job (`garage bucket create` / `key import` /
`bucket allow`).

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
   path (see Decision 6 / ADR-026).

### Delivery

A. **Garage workload (StatefulSet/Service/ConfigMap) as `kubernetes_*` HCL.**
   Rejected (Vitaly 2026-10-30). Placement in `terraform/object-storage.tf`
   (namespace, Secrets, NetworkPolicy) was right; writing the
   StatefulSet/Service/ConfigMap as HCL was not.

B. **Vendor the official chart 0.10.4** and `helm_release` it from a local
   path. **Rejected** (F5): no Helm repo/OCI, bootstrap args omit
   `--default-bucket`, cluster-wide Role/CRD by default, extra Service
   port 3902, busybox init, `lookup` RPC Secret.

C. Third-party Artifact Hub / community OCI chart. Rejected: unofficial,
   extra supply-chain hop.

D. Argo CD Application (git or helm source). **Rejected.** `features.yaml`
   is global (F2); ApplicationSet helm mode needs `chartRepo`; secrets
   must stay outside Argo; k3d may not have Argo. Vitaly: Terraform
   `helm_release`, not Argo.

E. **Our own Helm chart in this repo + Terraform `helm_release` (local
   path).** **Chosen** (Vitaly 2026-10-30). Templates: Decision 3. Chart
   path **`helm/charts/garage`**. `helm_release`
   `chart = "${path.module}/../helm/charts/garage"` (F9).
   `count = var.object_storage_enabled ? 1 : 0`. Flag in
   `terraform/variables.tf` (default `false`); `examples/complete`
   hardcodes `object_storage_enabled = true` (no wrapper variable);
   `examples/disaster-recovery` does not pass it. Secrets, `random_*`, and outputs stay
   Terraform (Decision 6).

### Bucket and key provisioning

- **(i) Bucket and key through `GARAGE_DEFAULT_*` env, fed by Terraform
  variables.** Default path is **generic** (`object_storage_bucket =
  "default"`, keys `null` → generate). **Chosen for v1.** v1 has the
  **singular** `object_storage_bucket` only (Decision 15). Extra
  consumers later get their own bucket/key the same way (pass the var)
  or a future list; do **not** add a plural `object_storage_buckets` in
  this ADR.
  **Superseded by [ADR-026](ADR-026-verdaccio-npm-registry.md) / `master`:**
  `var.object_storage_buckets` exists and `examples/complete` sets
  `["argocd", "verdaccio"]`.
- (iii) Terraform `aws` provider or a community Garage provider. Rejected.
  Terraform runs outside the cluster and the ClusterIP endpoint is not
  reachable at plan time on greenfield; that would need a port-forward.
- (iv) A third-party Garage operator. Rejected: not worth adding another
  operator.

## Decision

1. **Flag `object_storage_enabled`** (bool, default `false`) in
   `terraform/variables.tf`. The name is engine-neutral and does not clash
   with `s3_validation_enabled` or the `*_backup_s3_*` vars (F3).
   Rejected name: `garage_enabled`.
   - `examples/complete/main.tf` (k3d) hardcodes
     `object_storage_enabled = true` (no `examples/complete` variable; k3d
     always deploys Garage).
   - `terraform/` (prod) does **not** enable it.
   - `examples/disaster-recovery/main.tf` does **not** pass it, so DR stays `false`.
   - Turning it on in prod later means an explicit tfvars change and a new
     review. The same chart may be reused if prod is enabled later; v1
     keeps the flag off. Flag-off k3d checks use a temporary edit of
     `main.tf` (or plan against `terraform/` with the flag false), not
     `TF_VAR_object_storage_enabled`.

2. **Engine:** Garage `dxflrs/garage:v2.5.0@sha256:677e5b75…a5a5`, run as
   `/garage server --single-node --default-bucket`. Bumps are explicit PRs,
   and each one reads the upgrade notes, because there is no downgrade (F4).
   RustFS 1.0.x is the fallback only if the test plan fails.

3. **Delivery (our chart + `helm_release`, Backstage placement):**
   - **Chart (in git, no cluster objects until Helm installs it):**
     path **`helm/charts/garage`** (decided). `Chart.yaml`: **name
     `garage`**, **version `0.1.0`**, **appVersion `v2.5.0`**. Minimal
     templates. Templates are written from scratch; do not copy upstream
     chart files. StatefulSet (1 replica, two `volumeClaimTemplates`),
     ConfigMap with **our** `garage.toml` (Decision 7), ClusterIP
     **Service on 3900 only**. No ServiceAccount (use `default` in the
     namespace; no RBAC). Pod spec
     **`automountServiceAccountToken: false`** (Garage never calls the
     Kubernetes API). **No** ClusterRole, Role, CRD, Ingress,
     admin/metrics Service, busybox init, or `[kubernetes_discovery]`.
     NetworkPolicy stays in **Terraform** (Decision 13), not the chart.
     Values cover image repository + digest, PVC sizes, resources, probes
     on 3903, and the Secret **names** for env. Container command
     `/garage`, args `server --single-node --default-bucket`. Env from
     `secretKeyRef`: `GARAGE_DEFAULT_*` and `GARAGE_RPC_SECRET`.
   - **Bump `Chart.yaml` `version` on every chart change** (AGENTS.md,
     Local Helm charts). Garage starts at **`0.1.0`**. Do **not** set
     `helm_release.version` in HCL. Do **not** set `upgrade_install`.
     For a local chart, hashicorp/helm **3.1.1** `ModifyPlan` copies
     `version` from `Chart.yaml` (`resource_helm_release.go`); a
     Chart.yaml bump already plans an update. A mismatched
     `helm_release.version` pin **fails plan** (`Planned version is
     different from configured version`). If `upgrade_install` is true
     and `version` is unset, `ModifyPlan` prefers the **installed**
     release version over `Chart.yaml`. Without provider-wide
     `experiments { manifest = true }` the provider still compares
     **values and version**, not rendered templates. **Rejected:**
     enabling `manifest = true` (provider-wide; would change every prod
     `helm_release` and break Decision 6). **`upgrade_install` stayed
     false** on create and on the Chart.yaml bump (**verified on k3d
     2026-10-30**, rows 6 and 14).
   - **Terraform** (`terraform/object-storage.tf` and counted secrets /
     outputs): namespace, Secrets, `random_*`, `helm_release`, outputs,
     NetworkPolicy (not the Garage workload as `kubernetes_*`; Delivery
     A). `helm_release` uses a **local path**
     (`chart = "${path.module}/../helm/charts/garage"`, no `repository`;
     F9). `count = var.object_storage_enabled ? 1 : 0`.
     `create_namespace = false` (Decision 4). `depends_on` the namespace
     and both Secrets so Helm uninstall runs **before** namespace
     deletion. No `features.yaml` entry. Not Mailpit-only placement.
   - **CI (implement PR, not this docs PR):** add one small job for
     `helm/charts/**` that runs `helm lint`, `helm template`, and a
     version check that **loops over every changed `helm/charts/*/`
     directory** (not garage-only). If that directory has no
     `Chart.yaml` on `master`, the check **passes** (the PR that adds
     the chart). Otherwise the `version:` line must differ from
     `master`. Checkout must use **`fetch-depth: 0`** (or fetch
     `master` first): existing workflows use `actions/checkout@v4` with
     the default depth **1** (`homepage-checks.yaml` and the others).
     Do not treat adding `helm/charts/**` to the Homepage-checks path
     filter as enough (`homepage-checks.yaml` today watches `argocd/**`,
     `terraform/**`, `examples/**`, scripts — **not** `helm/charts/**`;
     `dr-test.yaml` is `workflow_dispatch` only). Row 23.
   Namespace name in `locals { garage_namespace = "garage" }`
   (AGENTS.md). Chart files in git are not Terraform resources (Decision
   6).

4. **Namespace:** dedicated `garage` namespace
   (`kubernetes_namespace_v1.garage`, gated, name = `local.garage_namespace`).
   Terraform owns it. **`helm_release` `create_namespace = false`** is an
   explicit **AGENTS.md exception** (AGENTS.md says `create_namespace =
   true` on Helm releases): Secrets must exist before the release.
   Precedents: `terraform/sops-secrets-operator.tf` (`create_namespace =
   false`; age Secret first) and `terraform/postgresql.tf` (namespace
   created separately; `create_namespace` omitted, Helm default false).
   It is **not** `platform-system` or `platform-apps`. Garage keys unlock
   all stored data; a Secret-read Role in a shared namespace would expose
   them (F6). No CRDs and no cluster-scoped RBAC (the chart must not
   render them). This ADR creates **no objects outside `garage`**. With
   the flag off, prod/DR plans also have no `helm_release`, no Garage
   `random_*`, and no output changes (Decision 6).

5. **Buckets, keys, generic credentials (no Verdaccio Secret):**
   - At first start, with **no manual step**, create one bucket and one
     access key. Primary path: Garage 2.5.0 `--default-bucket` with env
     from the Terraform variables below. When variables are **not**
     passed, Terraform generates **generic** shared keys and a
     **generic** bucket.
     **Nothing Verdaccio-specific** is in `terraform/` or
     `examples/complete` defaults (Decision 15).
   - **This ADR does not create `verdaccio-s3`, Reloader annotations, or
     Hetzner-switched consumer Secrets.** Those move to **ADR-026**.
   - **Variables** (in `terraform/variables.tf`; `examples/complete`
     passes the module default `"default"`):

     | Variable | Type | Default | Role |
     | --- | --- | --- | --- |
     | `object_storage_bucket` | `string` (non-empty) | `"default"` | `GARAGE_DEFAULT_BUCKET` and `S3_BUCKET` in the generic credentials Secret |
     | `object_storage_access_key_id` | `string` | `null` | `GARAGE_DEFAULT_ACCESS_KEY` and `AWS_ACCESS_KEY_ID`. `null` → Terraform generates |
     | `object_storage_secret_access_key` | `string`, `sensitive = true` | `null` | `GARAGE_DEFAULT_SECRET_KEY` and `AWS_SECRET_ACCESS_KEY`. `null` → Terraform generates |

     Placeholders only (not real keys): id `GKaaaabbbbccccddddeeeeffff`,
     secret `aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa`.
   - **Generation (when the flag is on and both key variables are
     `null`):** `random_id` resources that **mirror** Garage `Key::new`
     at v2.5.0 (`src/model/key_table.rs`): access key id = `"GK"` + 24
     lowercase hex (`byte_length = 12` → `.hex`, count when
     `object_storage_access_key_id == null`), secret = 64 lowercase hex
     (`byte_length = 32` → `.hex`, count when
     `object_storage_secret_access_key == null`). Pair validation keeps
     both null or both set, so the counts stay aligned. They do not call
     `Key::new`; they match its output shape. Flag off, or both key vars
     set, means `count = 0`.
   - **Import format (what `--default-access-key` actually accepts):**
     `Key::import` is **looser** than `Key::new`. Verified at tag
     `v2.5.0`: key id length ≥ 8, characters ASCII alnum plus `-_.`;
     secret length ≥ 16, characters graphic ASCII (U+0021–U+007E). The
     official quick-start example (`GK` + 32 hex, 64 hex secret) is valid
     import but is **not** the `Key::new` shape. Terraform **validation
     when values are set** uses the **`Key::new` / generated** shape:
     `^GK[0-9a-f]{24}$` and `^[0-9a-f]{64}$`. That is **stricter than
     import**. A `GK`+32-hex docs-style id is **rejected** by this
     validation on purpose.
   - **Validation must fail plan** (a `check` block is only a warning; do
     not use `check` for this). Use variable `validation` (Terraform
     **>= 1.9** can reference other variables; this repo already does:
     `terraform/variables.tf` `pocketid_api_token` references
     `var.argocd_enabled`). `terraform/` has **no** `required_version`.
     Nested `terraform/modules/cursor-self-hosted-agents/versions.tf`
     pins `>= 1.15.0`. `devbox.json` pins `terraform@1.15.0`. Record
     the assumption **>= 1.9** (lab runs 1.15.0). `regex()` on `null`
     errors, so guard with `== null || can(regex(...))`:

     ```hcl
     validation {
       condition     = length(trimspace(var.object_storage_bucket)) > 0
       error_message = "object_storage_bucket must be a non-empty string."
     }

     validation {
       condition = (
         var.object_storage_access_key_id == null ||
         can(regex("^GK[0-9a-f]{24}$", var.object_storage_access_key_id))
       )
       error_message = "object_storage_access_key_id must be null or GK + 24 lowercase hex."
     }

     validation {
       condition = (
         var.object_storage_secret_access_key == null ||
         can(regex("^[0-9a-f]{64}$", var.object_storage_secret_access_key))
       )
       error_message = "object_storage_secret_access_key must be null or 64 lowercase hex."
     }

     validation {
       condition = (
         (var.object_storage_access_key_id == null) ==
         (var.object_storage_secret_access_key == null)
       )
       error_message = "Set both object_storage access-key variables, or leave both null."
     }
     ```

     A resource `precondition` with the same both-or-neither expression
     is an equivalent plan-failing alternative. Do not document `check`.
   - **Who creates what:**

     | Object | Namespace | Name | Created by |
     | --- | --- | --- | --- |
     | Namespace | `garage` | `garage` | **Terraform** `kubernetes_namespace_v1` |
     | Generic credentials | **`garage`** | **`object-storage-credentials`** | **Terraform**. One Secret: AWS/S3 contract (`AWS_ENDPOINT_URL`, `AWS_REGION`, `S3_BUCKET`, `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `S3_FORCE_PATH_STYLE`) **and** `GARAGE_DEFAULT_ACCESS_KEY`, `GARAGE_DEFAULT_SECRET_KEY`, `GARAGE_DEFAULT_BUCKET`. No sibling. Chart `secretKeyRef`s this Secret. |
     | RPC Secret | `garage` | e.g. `garage-rpc` | **Terraform** (`random_id` + `kubernetes_secret_v1`, key `GARAGE_RPC_SECRET`). Chart `secretKeyRef`s it. Do not use Helm `lookup`. |
     | `random_*`, root outputs | — | — | **Terraform** (Decision 6 counts / null outputs) |
     | `helm_release` | `garage` | release name `garage` | **Terraform**; `chart = "${path.module}/../helm/charts/garage"` |
     | StatefulSet, ConfigMap (`garage.toml`), Service **3900 only** | `garage` | from chart | **Our Helm chart** |
     | NetworkPolicy | `garage` | generic | **Terraform** (Decision 13), not the chart |
     | Default bucket + key | Garage data | `var.object_storage_bucket` | `--default-bucket` at first start |
     | `verdaccio-s3`, Reloader, Hetzner consumer values | — | — | **ADR-026**. Not this ADR. |

   - **Namespace of `object-storage-credentials`:** **`garage`.** A Pod in
     another namespace **cannot** `secretKeyRef` / mount a Secret from
     `garage`. Consumers (ADR-026) use **Terraform outputs** from this
     module (`object_storage_endpoint`, `object_storage_region`,
     `object_storage_bucket`, sensitive access keys) or the **same input
     variables**, and create their own Secret in their namespace. Putting
     the generic Secret in `platform-apps` would add an object **outside
     `garage`**.
   - In-cluster values on the generic Secret:
     `http://garage.garage.svc.cluster.local:3900`, `garage`,
     `var.object_storage_bucket`, the resolved keys, `true`. Path-style is
     required because there is no wildcard DNS.
   - RPC secret stays a separate `random_id` in the `garage` namespace
     (`GARAGE_RPC_SECRET`; count in Decision 6); not these S3 variables.
   - Outputs (root of `terraform/`): `object_storage_endpoint`,
     `object_storage_region`, `object_storage_bucket` (non-sensitive),
     and the access keys as `sensitive = true` (Decision 6).

6. **Prod / DR while `object_storage_enabled` is false (zero-diff):**
   this module creates **zero** resources. Chart files in git do not
   appear in the plan. External Hetzner buckets and per-app Secrets
   (`verdaccio-s3`, SOPS tfvars) are **ADR-026** / each consumer. Scope:
   **no objects outside `garage`**, and with the flag off nothing inside
   `garage` either. Prod and DR plans stay unchanged.
   - `helm_release`: `count = var.object_storage_enabled ? 1 : 0`
   - Namespace, credentials Secret, RPC Secret, NetworkPolicy:
     `count = var.object_storage_enabled ? 1 : 0`
     (NetworkPolicy also requires `network_policies_enabled`)
   - S3-key `random_id` (access `byte_length = 12`, secret
     `byte_length = 32`): access count when
     `object_storage_enabled && object_storage_access_key_id == null`;
     secret count when
     `object_storage_enabled && object_storage_secret_access_key == null`
     (pair validation keeps them equivalent).
   - RPC `random_id` (`byte_length = 32`):
     `count = var.object_storage_enabled ? 1 : 0`
   - Every new root output (`object_storage_endpoint`,
     `object_storage_region`, `object_storage_bucket`, sensitive
     access-key outputs):
     `var.object_storage_enabled ? … : null`, using `one()` / `try()`
     on counted refs. The **first** plan after these output blocks land
     still lists them as **new outputs** (null when the flag is off);
     “zero-diff” / test rows mean **no Garage resources and no
     non-null secret materialization**, not “Terraform reports zero
     output additions on first merge.”

7. **Config.** Non-secret `garage.toml` in the **chart ConfigMap**.
   **Never** put `rpc_secret` (or S3 keys) in that ConfigMap. No
   `[kubernetes_discovery]`, no `s3_web`. Chart args
   `/garage server --single-node --default-bucket`. Env
   `GARAGE_RPC_SECRET` and `GARAGE_DEFAULT_*` from Terraform Secrets
   via `secretKeyRef` (Decision 5). No busybox init and no `sed` of a
   toml placeholder.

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
     metadata PVC; Garage keeps the two most recent). Off-cluster backup
     of metadata snapshots was **declined**; no metadata-backup CronJob.
   - **`rpc_secret`:** Terraform `random_id` with `byte_length = 32` and
     `count = var.object_storage_enabled ? 1 : 0`, pass `.hex` (64 hex
     chars = 32 bytes) as env **`GARAGE_RPC_SECRET`** from `secretKeyRef`.
     The config manual lists `GARAGE_RPC_SECRET` /
     `GARAGE_RPC_SECRET_FILE` as overrides for `rpc_secret` /
     `rpc_secret_file`. Do not use the ConfigMap for this value.
   - S3 access key/secret and default bucket: env
     `GARAGE_DEFAULT_ACCESS_KEY`, `GARAGE_DEFAULT_SECRET_KEY`,
     `GARAGE_DEFAULT_BUCKET` from **`object-storage-credentials`** (same
     Secret as the AWS/S3 keys; no sibling), not the ConfigMap.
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
   256Mi, memory **limit 1Gi** (kept as decided). Idle single node
   `kubectl top` **7Mi** (**verified on k3d 2026-10-30**; idle-only, no
   load test).

9. **Exposure:** ClusterIP **Service port 3900 (S3) only** (chart must
   not render 3902). Container ports: 3900 (S3), 3901 (RPC, not on the
   Service), 3903 (admin/health, not on the Service). No Tailscale
   Ingress, no admin Service, no metrics Service in v1. Liveness and
   readiness probes: HTTP `/health` on **container port 3903** (chart
   values).

10. **DR:** never enabled. DR uses the **same external S3 as prod**
    (Hetzner). Do not wire `object_storage_enabled` through
    `examples/disaster-recovery/main.tf`.

11. **Metrics:** none in v1. No ServiceMonitor. Add `/metrics` on 3903 only
    when a monitoring stack exists on dev and a later change asks for it.

12. **Reloader / Verdaccio consumer Secret: out of scope.** Carried to
    **ADR-026** (`verdaccio-s3` in `platform-apps`, Reloader annotation,
    secret-change restart test, Hetzner values when Garage is off). This
    ADR's Garage resources do not carry Reloader annotations. Reloader
    does not watch `garage` (v1 has **no** key rotation; Decision 14).

13. **NetworkPolicy** (ADR-019 §4 pattern) stays in **Terraform**
    (`kubernetes_network_policy_v1`, not a chart template), gated
    `count = var.object_storage_enabled && var.network_policies_enabled ? 1 : 0`:
    - Default-deny ingress in namespace `garage`.
    - Allow TCP **3900** to the Garage pod from **every pod** in
      namespace `platform-apps` (`namespaceSelector` only; no
      `podSelector` in v1). That includes a test client and future
      consumers. Do not open 3901 or 3903.
    - Implement PR updates `variable "network_policies_enabled"`
      description in `terraform/variables.tf` so it covers **`garage`** as
      well as `platform-apps` / `platform-system` (today it names only the
      shared namespaces).
    - Default is `false` in `terraform/` and in `examples/complete`. On
      k3d `homelab-sandbox` the embedded NetworkPolicy controller is
      **enabled and running** (kube-router **v2.2.1** in the k3s
      process; k3s args `--disable=servicelb` only, no
      `--disable-network-policy`). Policies, ipsets, and `KUBE-NWPLCY-*`
      chains exist, but `KUBE-ROUTER-FORWARD` / `KUBE-ROUTER-OUTPUT`
      stay **empty**, so nothing is attached and traffic falls through.
      Why is **not diagnosed**. NetworkPolicy **deny is not enforced**
      on that cluster (cluster/environment issue, not a chart or
      selector bug; row 18 failed deny twice). ADR-019 policies are
      therefore **not enforced there either**. Prod Talos + flannel also
      does not enforce NetworkPolicy. Garage is off on prod anyway.
      Re-run the deny check on a cluster where the FORWARD/OUTPUT hooks
      actually attach (`TF_VAR_network_policies_enabled=true`). Egress
      stays open.
    - Kubelet probes use pod IP:3903. On the 2026-10-30 run `garage-0`
      stayed Ready with default-deny **policies present but not
      enforced**, so probes under **enforced** default-deny remain
      **UNVERIFIED**.

14. **Key rotation in v1: no.** Do not implement keepers, checksum rolls,
    Reloader in `garage`, or CLI delete-old-key. Garage v2.5.0 refuses
    to start if the same key id is re-imported with a new secret; a
    deleted key cannot be re-imported; a new key id leaves the old key
    with access on the bootstrap bucket. Reloader does not watch
    `garage`, so a Secret change would not roll the STS anyway. Change
    `object_storage_access_key_id` / `object_storage_secret_access_key`
    / `object_storage_bucket` (or regenerate defaults) **only** by
    changing the variables **and recreating the dev environment**
    (delete the `garage` namespace / PVCs, or rebuild the k3d cluster),
    then apply. Updating the credentials Secret alone does not change
    Garage’s on-disk bootstrap key/bucket. Consumer Secret rotation is
    ADR-026. **ADR-026 Decision 4:** no rotation of `verdaccio-s3` in v1.

15. **`examples/complete` bucket in v1:** the wrapper does **not**
    hardcode the bucket. `examples/complete/variables.tf` declares
    `object_storage_bucket` (default `"default"`),
    `object_storage_access_key_id` (default `null`) and
    `object_storage_secret_access_key` (default `null`,
    `sensitive = true`); `main.tf` passes all three to `module "k8s"`.
    `examples/complete/outputs.tf` re-exports the five
    `object_storage_*` module outputs (keys `sensitive`) for k3d /
    ADR-026. When those `TF_VAR_*`s are **unset**, the defaults apply
    (`just provision`, rows 6–9 → bucket `"default"`). `"verdaccio"` is
    set only in test row 17 via `TF_VAR_object_storage_bucket` (and
    later in ADR-026). `just` drops extra `-var`. Without that wiring,
    `TF_VAR_*` are silently ignored and rows 17 and 19 cannot pass.

    **Amended / superseded by [ADR-026](ADR-026-verdaccio-npm-registry.md)
    (2026-10-31):** `master` has `var.object_storage_buckets` and
    `examples/complete/main.tf` sets
    `object_storage_buckets = ["argocd", "verdaccio"]`. The singular
    `object_storage_bucket` remains the Garage bootstrap bucket; the
    plural list is what creates extra buckets (including `verdaccio`).
    ADR-026 Decision 32.1.3: only the plural list satisfies the
    Verdaccio precondition.

All Decisions above were confirmed by Vitaly on 2026-10-30. Status remains
**Proposed** (not Accepted).

## Open questions

None.

Remaining **UNVERIFIED** (evidence gaps, not owner decisions): Object
Lock, snapshot interval, NetworkPolicy **deny** on a cluster where
kube-router FORWARD/OUTPUT hooks attach, probes under **enforced**
default-deny, load-test memory (idle 7Mi only), rows 4–5
Application-CRD plan failure (not reproduced: CRDs were already present
on that cluster). Why `KUBE-ROUTER-FORWARD`/`OUTPUT` stay empty on
homelab-sandbox is **not diagnosed**.

**Verified on k3d 2026-10-30** (tested merge
`283367fd06eeaf4af351ae41b35def0b407a6a4a` = #62 `b0dc2e0` merged
`--no-ff` with #61 `6d8d368`, throwaway branch `archy/adr-025-k3d`;
worker `homelab-sandbox-101`; rows 4–17, 19, 21 passed): restart
idempotency (pod delete keeps bucket/key/object), PVC reclaim on
namespace delete with `local-path`, `upgrade_install` false on create
and on Chart.yaml bump, idle memory 7Mi. Row 18 allow-path and
selectors passed; deny **failed** twice (policies present, not
enforced). Redacted command output for rows 6, 7, 9, 14, 17, 18 is in
[PR #61](https://github.com/vymarkov/k8s-homelab/pull/61) (body
`<details>` and the evidence comment).

## Consequences

- Dev (k3d `examples/complete`) gets working S3 with zero Hetzner secrets.
  **Prod and DR plans are unchanged:** the flag defaults to false, DR does
  not wire it, this ADR creates **no objects outside `garage`**, and a
  flag-off plan has no `helm_release`, no `random_*`, and no output
  changes. Chart YAML in git is not a plan diff.
- Consumers (ADR-026) copy endpoint/bucket/keys via Terraform outputs into
  their own namespace Secret. App manifests stay identical across
  environments once that consumer ADR exists.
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
- AGPL-3.0 applies to the **Garage binary** we run unmodified. Templates:
  Decision 3.
- No S3 versioning or Object Lock (**UNVERIFIED**). Consumers must not rely
  on them.
- Generic credentials live in `garage`, so they are outside Reloader's
  `platform-apps` Secret-read Role. Consumer Reloader blast radius is
  ADR-026.
- NetworkPolicy objects are created when the flag is on. On k3d
  `homelab-sandbox` the controller runs (v2.2.1) but
  `KUBE-ROUTER-FORWARD`/`OUTPUT` stay empty, so **deny is not
  enforced** (row 18 failed twice; ADR-019 policies would not be
  enforced there either). On prod flannel it is documentation only, and
  Garage is not enabled there.

## Rollout (k3d first, prod untouched)

1. Implement on a branch. Run the test plan only on the approved k3d
   worker **`homelab-sandbox-101`** (`just` inside devbox). Cluster name is
   **`homelab-sandbox`**. Never run k3d on a Cursor cloud box.
2. **Prod plan (`terraform/`) and DR plan (`examples/disaster-recovery/`): Vitaly only.**
   Agents never `plan`/`apply` prod or DR, and never point those backends
   at k3d.
3. Merge only after Vitaly approves (merge commit). Agents never apply prod
   or DR.

## Rollback

- Set `object_storage_enabled = false` (or revert) and apply. Terraform
  destroys the counted `helm_release` (Helm uninstall of release
  `garage`), Secrets, NetworkPolicy, and the `garage` namespace when
  those resources' count drops to 0. Destroy order: `helm_release`
  `depends_on` the namespace and Secrets so uninstall runs **before**
  the namespace is deleted.
- Deleting the **StatefulSet alone** (or Helm uninstall **without**
  deleting the namespace) does **not** delete `volumeClaimTemplates`
  PVCs (Kubernetes default retention is Retain). **If the `garage`
  namespace is kept, the PVCs and their data stay.** Reclaim policy
  `Delete` (k3d `local-path`) only applies **after a PVC is actually
  deleted** (for example when the namespace is deleted). **Verified on
  k3d 2026-10-30** with `local-path`: namespace delete reclaimed the
  PVCs (row 16). This module also deletes the namespace when the flag
  goes false, which deletes the PVCs.
- No CRD or cluster-scoped leftovers (our chart must not create them).
  No `platform-apps` objects to clean up. Chart files under
  `helm/charts/garage` remain in git until a revert; they are unused
  while the flag is off.

## Test plan

**Evidence format for every row when it is executed:** git commit SHA,
machine hostname, cluster name (`homelab-sandbox`), exact commands, and
output with secrets redacted.

**Run 2026-10-30/31** on worker **`homelab-sandbox-101`**, cluster
**`homelab-sandbox`**. Tested merge commit
**`283367fd06eeaf4af351ae41b35def0b407a6a4a`** (GitHub throwaway
`archy/adr-025-k3d` = `origin/cursor/adr-025-impl-1eba` @ `b0dc2e09`
merged `--no-ff` with `origin/cursor/adr-025-in-cluster-s3-4311` @
`6d8d3680`). Node `k3d-homelab-sandbox-server-0`
(`rancher/k3s:v1.32.5-k3s1`), flannel. Rows 4–17, 19, 21 **passed**.
Row 18 allow-path **passed**, deny **failed twice** (see that row).
Rows 1, 2, 3, 20: **Not run** (scope of this run; 2–3 prod/DR are
Vitaly only). Row 22: describe only (do not run). Row 23: CI job
exists, green on PR #62 head `92fb03b` (`check-helm-charts` SUCCESS).
Rows 4–5 Application-CRD plan failure was **not reproduced** (CRDs
already present). Redacted outputs for rows 6, 7, 9, 14, 17, 18:
[PR #61](https://github.com/vymarkov/k8s-homelab/pull/61).

**Where:** k3d only on the approved worker **`homelab-sandbox-101`**. That
string is the `just provision` **env** argument (Tailscale DNS suffix), not
the cluster name. Cluster name is **`homelab-sandbox`**
(`K3D_CLUSTER_NAME`, default in `examples/complete/justfile`). Never cloud
agent VMs.

**How to invoke terraform on k3d** (`examples/complete` only; never
`terraform -chdir=terraform`). `just provision` sets `TF_CLI_ARGS`
itself (`examples/complete/justfile` export at the `TF_CLI_ARGS='-var=env={{env}}'`
line). A bare `terraform` run gets `env = "sandbox"` from
`examples/complete/variables.tf`, which changes Tailscale MagicDNS names
and gives false failures (rows 10, 14, 15, 17, 18).
- **Rows 4–5 (plans before row 6, after `just k3d-up`):**
  `eval "$(just k3d-env)"` then **export once** (no `TF_CLI_ARGS` on
  these plans):
  `export TF_VAR_env=homelab-sandbox-101`
  `export TF_VAR_argocd_root_app_enabled=false`
  `export TF_VAR_pocketid_oidc_enabled=false`
  `export TF_VAR_coder_enabled=false`
  Row 5 also temporarily sets `object_storage_enabled = false` in
  `examples/complete/main.tf` (no wrapper variable). Plan only.
  Mirrors provision stage 1 (`justfile` apply with those three `-var`s).
  Fresh k3d otherwise errors on
  `module.k8s.kubernetes_manifest.argocd_root` (`terraform/argocd.tf`:
  needs Application CRDs at plan time;
  `argocd_root_app_enabled` defaults **true** in
  `examples/complete/variables.tf`). Plans **passed** on k3d 2026-10-30
  with CRDs already present; the greenfield CRD failure was **not
  reproduced**. Do **not** unset those flags until the step before row 6.
- **Before row 6:**
  `unset TF_VAR_argocd_root_app_enabled TF_VAR_pocketid_oidc_enabled TF_VAR_coder_enabled`
  (`TF_VAR_env` stays). Restore `object_storage_enabled = true` in
  `examples/complete/main.tf` if row 5 flipped it.
- **Every plan/apply after row 6:**
  `eval "$(just k3d-env)"; TF_CLI_ARGS='-var=env=homelab-sandbox-101' terraform -chdir=examples/complete plan|apply`
  (`just provision` already sets its own `TF_CLI_ARGS` env; later
  plan/apply still use this `TF_CLI_ARGS` line. `TF_VAR_env` remains
  exported from rows 4–5.)

**TF_VAR lifecycle** (once; row cells say “see above”):
- Rows 4–5: export `TF_VAR_env`, `TF_VAR_argocd_root_app_enabled=false`,
  `TF_VAR_pocketid_oidc_enabled=false`, `TF_VAR_coder_enabled=false`;
  row 5 also flips `object_storage_enabled = false` in
  `examples/complete/main.tf`.
- Before row 6: unset the three flags above; **keep `TF_VAR_env`**;
  restore `object_storage_enabled = true` in `main.tf`. A leftover
  `pocketid_oidc_enabled=false` / `coder_enabled=false` skips OIDC /
  Coder. A leftover `argocd_root_app_enabled=false` skips the root
  Application.
- Rows 15–16: set `object_storage_enabled = false` in
  `examples/complete/main.tf`, apply, then restore `true` before row 17.
- Rows 17–18 (until the required final step): keep
  `TF_VAR_object_storage_bucket`,
  `TF_VAR_object_storage_access_key_id`, and
  `TF_VAR_object_storage_secret_access_key` exported. If those three
  drop out, Terraform regenerates keys, rewrites
  `object-storage-credentials`, Reloader does not watch `garage`, Secret
  and running Garage disagree, row 18 gets access denied, and a later
  restart would import a second key (rotation Decision 14 excludes).
- Row 18 NP check: also `TF_VAR_network_policies_enabled=true`.
- **Row 18 required final step (evidence):** apply with
  `object_storage_enabled = false` in `main.tf`; then restore `true`,
  unset the three bucket/key `TF_VAR_*`s and
  `TF_VAR_network_policies_enabled`, and apply again; expect `garage-0`
  Ready with bucket `default`. Otherwise the next `just provision`
  regenerates keys (same Reloader / second-key failure as above).

**Prod / DR plans:** Vitaly only, on his machine, against the real
`terraform/` and `examples/disaster-recovery/` backends. Agents never apply prod or DR.

**`just destroy`:** agents must not run it without Vitaly's permission.
Row 22 describes the expected behaviour only (do not run).

**k3d order:** rows 4–5 are plans (stage-1 flags; see invoke above).
Unset those flags before row 6 (`TF_VAR_env` stays). Row 6 is the first
apply (`just provision`). Rows 6–14 need `garage-0` (14
restores the reviewed SHA). Rows 15–16 flag-off. Row 17 recreates garage
with explicit keys. **Row 18 is the last k3d row** because
`network_policies_enabled=true` adds default-deny ingress to
`platform-apps` and `platform-system`, which can block apps there that
have no allow rule (Homepage probes, apps behind Tailscale Ingress)
**when kube-router actually attaches FORWARD/OUTPUT**. On
`homelab-sandbox` the controller is running (v2.2.1) but those chains
stay empty, so deny is **not enforced** (failed twice; not a chart or
selector bug). Pocket ID is namespace `pocket-id`;
`kubernetes_network_policy_v1.mailpit_allow_smtp` in
`examples/complete/mailpit.tf` keeps OTP mail working. Then the required
final step (see TF_VAR lifecycle). Row 22 is `just destroy` (do not run).

**Offline chart rows (20–21):** `helm lint` / `helm template` on
`helm/charts/garage` only. No k3d, no kubeconfig. Run in the implement
PR once the chart exists. This docs-only change does not add chart files.

| # | Check | Expected | Status |
|---|-------|----------|--------|
| 1 | `terraform fmt -check` + `validate` (terraform/, examples/disaster-recovery/, examples/complete/) | clean | Not run (scope of this run) |
| 2 | Prod plan (`terraform/`). **Vitaly only** | No `helm_release.garage` (or equivalent), no Garage Kubernetes resources, **no** `platform-apps` Secret from this ADR, **no `random_*` resources**. Outputs may appear as **new null** on the first merge plan; after that, flag-off plans must not materialize non-null `object_storage_*` values | Not run (Vitaly only) |
| 3 | DR plan (`examples/disaster-recovery/`). **Vitaly only** | Same: nothing outside (or inside) `garage`; **no `helm_release`**, **no `random_*`**. Same null-output note as row 2 | Not run (Vitaly only) |
| 4 | After `just k3d-up` + `eval "$(just k3d-env)"`, export `TF_VAR_env` / `TF_VAR_argocd_root_app_enabled` / `TF_VAR_pocketid_oidc_enabled` / `TF_VAR_coder_enabled` (see invoke). **Plan only.** Flag default `true`; no bucket/key overrides. Never prod `terraform/` | `helm_release` count 1, `chart = "${path.module}/../helm/charts/garage"`; Garage workload only in `garage`; S3-key `random_id` **`count = 1`**; RPC `random_id` **`count = 1`**; bucket **`default`**; Secret `object-storage-credentials` in `garage`. **No** `verdaccio-s3`, **no** objects in `platform-apps` from this ADR. Application-CRD plan failure **not reproduced** (CRDs already present) | Passed 2026-10-30 |
| 5 | Same exports as row 4 plus temporary `object_storage_enabled = false` in `examples/complete/main.tf`. Plan only. Never prod `terraform/` | **creates nothing** (no `helm_release`, no namespace/STS/Service, no generic credentials Secret, **no `random_*`**; `object_storage_*` outputs null / no secret materialization). Application-CRD plan failure **not reproduced** (CRDs already present) | Passed 2026-10-30 (via `TF_VAR_`; re-check with `main.tf` flip) |
| 6 | First `unset TF_VAR_argocd_root_app_enabled TF_VAR_pocketid_oidc_enabled TF_VAR_coder_enabled` (`TF_VAR_env` stays); restore `object_storage_enabled = true` in `main.tf` if flipped. Then `just provision homelab-sandbox-101` (**first apply**). Then `helm -n garage status garage`. See above | apply OK, `garage-0` Ready, Helm release **deployed** | Passed 2026-10-30 |
| 7 | Defaults apply: `kubectl -n garage exec garage-0 -- /garage status` then `-- /garage bucket list` and `-- /garage key list` (no `sh`; config at `/etc/garage.toml`; `GARAGE_RPC_SECRET` already in the pod env). Confirm container args include `--default-bucket` | one healthy node; bucket **`default`** and its generated key exist after the **first apply**, no manual CLI, no Verdaccio names | Passed 2026-10-30 |
| 8 | Client on defaults path, **namespace `platform-apps`**: digest-pinned aws-cli. Copy `object-storage-credentials` from `garage` into a **temporary Secret in `platform-apps`** (do not print values); the aws-cli pod `secretKeyRef`s that copy. `garage` cannot be mounted from `platform-apps`; a client **inside `garage`** is the wrong place for this row (and is denied when default-deny is on). `aws s3 cp` put + get on `s3://default/`. Delete the temporary Secret afterwards | round-trip OK, path-style | Passed 2026-10-30 |
| 9 | Delete `garage-0`, wait Ready, read the object again | object survives; **`default`** bucket and the same key still valid | Passed 2026-10-30 |
| 10 | Second apply with no tf changes (after-row-6 invoke) | idempotent, no recreate loop | Passed 2026-10-30 |
| 11 | `kubectl get crd \| grep garage`, `kubectl get clusterrole \| grep garage` | nothing | Passed 2026-10-30 |
| 12 | Image: `kubectl -n garage get pod garage-0 -o jsonpath='{.status.containerStatuses[0].imageID}'` on the node's architecture (needs `garage-0` from row 6) | digest matches the pin in Decision 2 | Passed 2026-10-30 |
| 13 | Wrong-secret negative test: aws-cli with a deliberately bad `AWS_SECRET_ACCESS_KEY` against the same endpoint (needs `garage-0` from row 6) | access denied; Garage stays Ready | Passed 2026-10-30 |
| 14 | After row 6 (needs `garage-0`): add a **Service annotation** (not a label, not the pod template — a label via a shared helper can reach the StatefulSet `spec.selector`, which is immutable); bump `Chart.yaml` `version` only; apply (after-row-6 invoke). Then `git checkout -- helm/charts/garage` and apply once more | in-place `helm_release` update; release deployed; `garage-0` Ready; working tree matches the reviewed SHA. See above | Passed 2026-10-30 |
| 15 | Set `object_storage_enabled = false` in `examples/complete/main.tf` then apply (after-row-6 invoke). `helm list -A \| grep garage`. See above | garage namespace gone; Helm list has **no** garage release | Passed 2026-10-30 (via `TF_VAR_`; re-check with `main.tf` flip) |
| 16 | After row 15: `kubectl get pvc -A`, `kubectl get pv` (grep garage / leftover claims) | no PVC/PV leftovers once the namespace is gone | Passed 2026-10-30 |
| 17 | After 15–16, **fresh** `garage` only. Restore `object_storage_enabled = true` in `main.tf`. Set the three bucket/key `TF_VAR_*`s (Decision 5 placeholders: bucket `verdaccio`, id `GKaaaabbbbccccddddeeeeffff`, secret 64×`a`). Apply (after-row-6 invoke). `kubectl -n garage exec garage-0 -- /garage key list` and `-- /garage bucket list`. Hash-compare `object-storage-credentials` without printing. See above | only the **new** key and bucket `verdaccio`; S3-key `random_id` **`count = 0`**; `verdaccio-s3` NotFound. See above | Passed 2026-10-30 |
| 18 | **Last k3d row.** `TF_VAR_network_policies_enabled=true`. Put/get from a **`platform-apps`** client (temporary Secret copy; delete after). From namespace `default`, probe garage :3900. Watch `garage-0`. Then the **required final step** (see TF_VAR lifecycle). **Deviation (re-run):** only `TF_VAR_network_policies_enabled=true` on the restored Garage (no placeholder key `TF_VAR_*`s), because re-applying Decision-5 placeholders rewrites `object-storage-credentials` without rolling the STS. On `homelab-sandbox` the k3s NetworkPolicy controller is **enabled** (v2.2.1); policies/ipsets/`KUBE-NWPLCY-*` exist; `KUBE-ROUTER-FORWARD`/`OUTPUT` stay empty so traffic falls through. Deny **failed twice** (same node, source pod IP). Cluster/environment issue, not a chart or selector bug; selectors verified (`app.kubernetes.io/instance=garage`, `app.kubernetes.io/name=garage`). ADR-019 policies would not be enforced on this cluster either. Do not skip the restore step | Allow-path **PASS**. Deny **FAIL** twice: connected, HTTP 403 AccessDenied from Garage, not a timeout. `garage-0` Ready. After restore: `garage-0` Ready, bucket **`default`**, no NetworkPolicies. Evidence: SHA `283367fd`, PR #61 | Allow PASS; deny FAIL ×2 (2026-10-30/31) |
| 19 | Invalid key format or one-of-two key vars: **`examples/complete` plan** on `homelab-sandbox-101` (after-row-6 invoke, or stage-1 flags if before provision). Never `terraform/` | `terraform plan` **fails** (`validation` or `precondition`, not a `check` warning) | Passed 2026-10-30 |
| 20 | Offline: `helm lint helm/charts/garage`. No cluster | lint clean | Not run (scope of this run) |
| 21 | Offline: `helm template garage helm/charts/garage` with v1 values (digest image, `--default-bucket`, Secret names). No cluster | renders StatefulSet + ConfigMap + Service; args include `server --single-node --default-bucket`; toml has no `[kubernetes_discovery]`; **no** ClusterRole/RoleBinding/CRD; Service **ports only 3900** (no 3902, no admin Service); pod spec **`automountServiceAccountToken: false`** | Passed 2026-10-30 |
| 22 | Full `just destroy` (describe only; **do not run** without Vitaly's permission) | must not hang; cluster and TF state for the sandbox tear down | Describe only (do not run) |
| 23 | Implement-PR CI job on `helm/charts/**`: `helm lint`, `helm template`, and a version check that loops over every changed `helm/charts/*/` directory (`Chart.yaml` on `master` missing ⇒ pass; else `version:` must differ from `master`). Job checkout uses `fetch-depth: 0` (or fetches `master` first). No k3d | job exists; **green** on PR #62 head `92fb03b` (`check-helm-charts` SUCCESS, GitHub 2026-10-31) | Green on #62 `92fb03b` |
