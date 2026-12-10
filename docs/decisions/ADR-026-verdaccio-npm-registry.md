# ADR-026: Private npm registry (Verdaccio) on S3, in `platform-apps`

- Status: Proposed — PR A (#64) shipped 2026-10-31 **14:19 WET** as
  `138cf779` (head `91e44b1d`); this docs PR and the Verdaccio
  workload remain Proposed until PR B
- Date: 2026-10-31
- Deciders: owner
- Related: [ADR-005](ADR-005-sops-in-cluster.md) (secrets / SOPS),
  [ADR-006](ADR-006-pocket-id-oidc-deploy-order.md) (Pocket ID, consumer wave >= 10),
  [ADR-015](ADR-015-stakater-reloader.md) (Reloader),
  [ADR-018](ADR-018-backstage.md) (Backstage, Reloader/Secret wiring model),
  [ADR-019](ADR-019-shared-platform-namespaces.md) (shared namespaces),
  [ADR-025](ADR-025-in-cluster-s3.md) (Garage; hands over
  `verdaccio-s3`, the Reloader annotation, Hetzner values and the
  secret-change restart test to this ADR). This ADR **supersedes**
  ADR-025 Decision 15 and Options (i) (~L217) on the plural bucket list
  (see F2 and Decision 32). ADR-025 Decision 14 still leaves consumer
  Secret rotation out of Garage; Decision 4 here does not rotate
  `verdaccio-s3` in v1.
- Trigger: the owner, «І починай роботу над npm registry». Revised 2026-10-31
  twice: after «Все як рекомендуюєш але деплоїти через argocd» (every open
  question became a decision as recommended; the workload is deployed by
  Argo CD, not a Terraform `helm_release`), and after «1. Реалізовуємо цей
  варіант»: there is **no Terraform-created Application**. Apps are enabled
  per cluster **in git**, through the existing ApplicationSet, with a base
  `features.yaml` plus a per-profile overlay `features.<profile>.yaml`.
  Revised again 2026-10-31 after PR #63 review
  (`#pullrequestreview-5722885075`): kustomize profile path, finalizer
  wording, pre-merge the owner checks, ADR-025 supersede, Secret/bucket
  ordering, Garage checksum/ACL citations. Revised again after
  `#pullrequestreview-5722954036`: plugin `init()` wipe risk (Decision 42),
  `argocd app get`/`manifests` for sourceType, branch-rendered appset
  generate, PR A branch name, agreed merge order #63 before #64,
  kustomize pin. #64 merged **first** at **14:19 WET** on 2026-10-31
  (`138cf779`, head `91e44b1d`), against that order.
  Revised after `#pullrequestreview-5722986312`: wait-s3 endpoint /
  path-style / securityContext / resources; honest residual wipe window;
  row 47 a/b/c. Revised after `#pullrequestreview-5723060744`:
  backups under `verdaccio-backup/`, fail-closed lists both prefixes,
  row 47 scale-garage + write/invalid-JSON controls, PR A row 16 pin
  exception. **#64 (PR A) is merged** into `master` at `138cf779`
  (head `91e44b1d`) at **14:19 WET** on 2026-10-31. Rows 10/11 are
  **due**, owner-only, UNVERIFIED. Rows 44–45 are historical;
  UNVERIFIED. This ADR does not claim prod or DR state. Revised after
  `#pullrequestreview-5723242296`: restore by `secret` continuity.
  Post-merge k3d run
  2026-10-31 (ADR head `17522a2e`, master `138cf779`,
  homelab-sandbox-101, context `k3d-homelab-sandbox`): **PASSED,
  relayed, not re-run by reviewer**. Sandbox root on
  `argocd/bootstrap@HEAD` (`138cf779`) runs the merge generator live
  (`features.yaml` + `features.prod.yaml`, mergeKeys `[name]`,
  `ErrorOccurred=False`, 17 apps + root Synced/Healthy). Row 12:
  plan only at `f0387223`. Row 16: live, no pin. Row 18: live
  `ErrorOccurred=True` (`f0387223`) plus generate-only exit 20
  (`91e44b1d`). `argocd --core` needs kube-context namespace
  `argocd`. Worker devbox: no `go` on PATH, no kustomize 5.7.0
  (`kubectl kustomize` v5.6.0). Revised after
  `#pullrequestreview-5723320780`: restore Job two-phase,
  `EXPECTED_SECRET_SHA8` required, no oldest-backup guess.
  Revised after `#pullrequestreview-5723342075`: skip pre-restore
  copy only on 404/`NoSuchKey`; `PICK` must be under
  `verdaccio-backup/`; list errors are fatal.
  Revised after `#pullrequestreview-5723373797`: skip copy only on
  exit 254 and a `(404)`/`(NoSuchKey)` HeadObject error.
  Revised after PR B (#65, head `cbad76d6`,
  `feat/verdaccio-adr-026`) k3d on homelab-sandbox-101: wait-s3
  first-boot seed; `enableServiceLinks: false`; aws-cli Python 2.7
  (no jq); checksum `WHEN_REQUIRED`; Ingress/NP stay Terraform;
  workflows under `docs/ci/` until a workflow-scoped push.
  Revised after `#pullrequestreview-5723857191` (PR B): sha8 is the
  phase 1 printed value (hash **without** newline); `ci` is an
  htpasswd line in Terraform, not `npm adduser`; Tailscale XFF /
  `trustProxy` is **OPEN**.
  Amended 2026-11-07 (ADR-028 / OTS): overlay rule now allows optional
  `valueFiles` (Decision 22.4). ApplicationSet `templatePatch` in
  `argocd/bootstrap/applicationset.yaml` layers them after the base
  `valueFile`; `scripts/check-features-overlays.sh` enforces the keys
  and that each basename exists under the app `valuesPath`.

## Context

The owner wants a private npm registry in the homelab: a place to publish
internal packages (`@vymarkov/*`, Backstage plugins, tooling) and a caching
proxy for `registry.npmjs.org`. ADR-025 added in-cluster S3 (Garage) for dev
so that the first consumer, Verdaccio, needs no Hetzner keys on k3d.

### Findings (repo, `master` after 82df877)

- **F1. Garage is ready for a Verdaccio bucket.** `terraform/object-storage.tf`
  (gated by `object_storage_enabled`, default `false`; prod/DR off) deploys
  `helm/charts/garage` (chart 0.1.2, Garage v2.5.0) into `garage`. In-cluster
  endpoint `http://garage.garage.svc.cluster.local:3900`, region `garage`,
  path-style. Generic Secret `object-storage-credentials` in `garage`
  (`AWS_*` + `GARAGE_DEFAULT_*`), outputs `object_storage_endpoint/region/
  bucket/access_key_id/secret_access_key` (keys sensitive, all `null` when off).
- **F2. A `verdaccio` bucket is listed for k3d in git (read from source,
  not a live cluster).** `master` has `var.object_storage_buckets` (list,
  default `[]`) and the chart's `garage-ensure-buckets` post-install/
  post-upgrade Job (digest-pinned `amazon/aws-cli` 2.22.35, path-style,
  idempotent `head-bucket` / `create-bucket` with the bootstrap key).
  `examples/complete/main.tf` passes
  `object_storage_buckets = ["argocd", "verdaccio"]`. Drift: ADR-025
  Options (i) (~L217) said "do not add a plural `object_storage_buckets`",
  and Decision 15 said the wrapper does not hardcode the bucket /
  `"verdaccio"` is only `TF_VAR_object_storage_bucket` later in ADR-026.
  Master and this ADR **supersede** those lines (Decision 32): the plural
  list is what counts.
- **F3. Buckets created by the Job use the shared bootstrap key.** There is no
  per-bucket key today. A Verdaccio-only key would need Garage CLI/admin API
  work that ADR-025 deliberately left out.
- **F4. Cross-namespace S3 is already allowed (when policies are on).**
  `garage_allow_s3` (`allow-s3-from-platform-apps`) admits TCP 3900 from the
  `platform-apps` namespace and from same-namespace pods (the bucket Job).
  Gated by `network_policies_enabled && object_storage_enabled`.
- **F5. NetworkPolicy deny is not enforced anywhere we test.** Prod is Talos +
  flannel (ADR-019). On `homelab-sandbox` the kube-router
  `KUBE-ROUTER-FORWARD`/`OUTPUT` hooks stay empty; ADR-025 row 18 deny failed
  twice. Allow-path tests are meaningful, deny tests are not.
- **F6. Shared namespace rules (ADR-019).** `platform-apps` is Terraform-owned
  (`kubernetes_namespace_v1.platform_apps`), always present. Every object is
  `<app>` / `<app>-*`, own ServiceAccount, `automountServiceAccountToken:
  false` unless the app calls the API, no Secret-reading Role except
  Reloader's. Default-deny ingress for `platform-apps` exists behind
  `network_policies_enabled`; Backstage has `backstage_allow_ingress`
  (`tailscale-system` -> 7007).
- **F7. Reloader already watches `platform-apps`.** `argocd/platform/reloader`
  chart 2.2.18: `watchGlobally: false`, `namespaces: [homepage,
  platform-apps]`, `reloadOnCreate: true`, `reloadStrategy: annotations`.
  Backstage puts explicit `secret.reloader.stakater.com/reload` /
  `configmap.reloader.stakater.com/reload` lists on the **Deployment
  metadata** (not the pod template). Because of `reloadOnCreate`, Backstage's
  TF ConfigMap `backstage-argocd` `depends_on` its Secret so the pod is not
  restarted before the token exists.
- **F8. How Argo CD Applications are made today** (`master` **before
  #64**, read 2026-10-31). **#64 is now on `master`** (`138cf779`,
  head `91e44b1d`): `argocd/bootstrap/kustomization.yaml` and
  `argocd/profiles/k3d` exist. Prod/DR live state is not claimed.
  - `terraform/argocd.tf`: `helm_release.argocd` (chart argo-cd 9.3.7, Argo
    CD v3.2.6) behind `argocd_enabled`; `kubernetes_manifest.argocd_root`
    behind `argocd_enabled && argocd_root_app_enabled` applies
    `yamldecode(file("argocd/root-app.yaml"))` unchanged. Private clone
    credentials: Secret `repo-k8s-homelab` (same repo URL).
  - `argocd/root-app.yaml` (`root`): a **plain directory** source, repo at
    `HEAD`, path `argocd/bootstrap`, automated prune/selfHeal, **no**
    resources-finalizer ("cascade finalizer hangs TF destroy after Helm
    removes the Argo controller"; "Soft-stop apps via features.yaml
    instead"). It has no parameters. So the **root Application object** is
    Terraform-owned, and **everything under `argocd/bootstrap`** (the
    ApplicationSet) is git-owned and reaches every cluster by root-app
    auto-sync.
  - `argocd/bootstrap/` holds only `applicationset.yaml` (no
    `kustomization.yaml`, no chart). ApplicationSet `homelab`:
    `goTemplate: true`, `missingkey=error`,
    `syncPolicy.preserveResourcesOnDeletion: true`, no `applicationsSync`
    policy (default: create, update and delete Applications). **One** git
    files generator on `argocd/config/features.yaml` at `HEAD`, with the
    selector `enabled: "true"` on that generator. Application name
    `{{.name}}`, annotations sync-wave `{{.wave}}`,
    `k8s-homelab.vymarkov/gitops-toggle: features.yaml`. The template has no
    finalizer.
  - `templatePatch`: `sourceKind: helm` gives multi-source (upstream
    `chartRepo`/`chart`/`chartVersion` plus
    `$values/{{.valuesPath}}/{{.valueFile}}`); anything else gives one source
    from this repo at `targetRevision: HEAD`, `path: {{.sourcePath}}`. A
    directory source that points at a chart directory is rendered by Argo as
    Helm with only the chart's own `values.yaml`. `autoSync: "true"` gives
    automated prune/selfHeal and `CreateNamespace` from `createNamespace`.
    **Every** generated Application gets `ignoreDifferences` for
    `/spec/template/metadata/annotations/reloader.stakater.com~1last-reloaded-from`
    on Deployments, StatefulSets and DaemonSets (ADR-015).
  - `argocd/config/features.yaml`: a YAML list, all values strings. Until
    now it was **global**: every cluster whose root app is on reads the same
    file at `HEAD` (ADR-023, ADR-025 F2). Two entries are `enabled: "false"`
    today (`platform-sops-secrets-operator`, `app-linkding`).
  - **Who else reads `features.yaml`.** `scripts/check-backstage.sh`
    (`enabled()` greps the base file), `scripts/check-homepage-appset.sh`
    (renders `templatePatch` with the Go renderer in
    `scripts/homepage-appset-render`, items taken from the base file),
    `scripts/check-homepage-manifests.sh`, docs (AGENTS.md, ADR-002/003/
    005/006/013/015/018/023/025, `argocd/config/README.md`). `terraform/
    atuin.tf`, `postgresql.tf` and `argocd-backup.tf` only mention it in
    comments.
  - **`var.env` is not an environment key.** It is the Tailscale MagicDNS
    suffix: default `"prod"` in `terraform/`, `"sandbox"` in
    `examples/complete`, and free-form per worker in tests
    (`TF_VAR_env=homelab-sandbox-101`). `examples/disaster-recovery/main.tf` passes
    `env = var.env` and `argocd_root_app_enabled` to the same module.
  - **Application CRD plan problem** (ADR-025 Verification notes):
    `kubernetes_manifest` needs the Application CRD at **plan** time, so
    `just provision` applies in stages (`argocd_root_app_enabled=false`,
    then `true`, then wait for `platform-pocket-id`, then a full apply).
  - **Our own charts** live under `helm/charts/<name>`. CI
    `.github/workflows/helm-charts.yaml` job `check-helm-charts` runs on
    `helm/charts/**` changes: `helm lint`, `helm template`, and the
    `Chart.yaml` `version` must increase vs `origin/master` (new charts
    pass). The check is path-based and does not care who deploys the chart.
- **F8a. Argo CD v3.2.6 generator semantics** (read from tag `v3.2.6`,
  chart argo-cd 9.3.7; `applicationset/generators/{merge,git,generator_spec_processor}.go`,
  2026-10-31). PR #63 review confirmed `merge.go`,
  `generator_spec_processor.go` and `git.go` match `release-3.2`.
  1. **Merge.** The first child is the base. For each later child, a param
     set whose `mergeKeys` values match a base set overrides it (goTemplate
     mode: `mergo.Merge(..., WithOverride)`, so nested maps merge). Sets
     that match no base set are **dropped silently**. Base sets with no
     match are kept as they are. In goTemplate mode merge keys must be
     top-level; `name` is.
  2. **Duplicates are fatal.** If two param sets *within one child* share
     the merge key, the whole generator fails (`ErrNonUniqueParamSets`).
  3. **Empty overlay is fine.** A child that yields zero param sets is not
     an error (the "generated no parameters" error is about zero
     *generators*, not zero params). A file containing `[]` yields zero sets.
     An empty file yields one empty set, which matches nothing and is
     dropped. A path that matches no file makes the repo-server list zero
     files, so zero sets (code path read, not run).
  4. **Selectors.** A `selector` on a child is applied *inside* the merge
     (before overriding). A `selector` on the top-level generator entry is
     applied to the merged output (`Transform` filters every generator type,
     merge included). So the existing `enabled: "true"` selector must move
     from the git child to the merge entry, or a base `"false"` could never
     be switched on.
  5. **File params.** In goTemplate mode each item also gets a `path` map
     (dir, basename, filename, ...). An overlay overrides it with its own
     file's values; the template does not use `path`.
- **F9. Exposure pattern.** Tailscale Ingress in Terraform:
  `ingress_class_name = "tailscale"`, host `<app>${local.ts_suffix}`,
  annotations `merge(local.tailscale_ingress_annotations,
  local.homepage_annotations["<app>"])` (`terraform/locals.tf`;
  `scripts/check-homepage-tf.sh` exists and is expected to cover new entries).
- **F10. OIDC pattern.** `terraform/pocketid-oidc.tf`: per app a
  `pocketid_group` + `pocketid_client` (PKCE), client secret only at create,
  seeded into `<app>-oidc` as an ADR-005 exception.

### Verdaccio facts (checked 2026-10-31)

- **Version.** `verdaccio` **7.0.2** is npm `latest` (published 2026-10-26),
  first 7.x stable was 7.0.0 on 2026-10-25. Node >= 24, Express 5, YAML-only
  config, package API requires Bearer tokens (`_authToken`, not `_auth`),
  server secret must be 32 characters, `/-/all` search removed. 6.x continues
  as `6.11.1` (`latest-6`, image tag `6`).
- **Image.** `verdaccio/verdaccio:7.0.2`, multi-arch index digest
  `sha256:5623458a61100ff2c89526752e8ea2db58ae2d494fa202c18bf4a508ec46892c`
  (amd64 `sha256:b31af41c…`, arm64 `sha256:978dcff7…`), Docker Hub, pushed
  2026-10-26. 7.0.2 removed the image `HEALTHCHECK` (it probed `localhost` ->
  `::1` while the server listens IPv4). Probes must use `GET /-/ping`.
- **License.** Verdaccio is **MIT** (npm metadata). No edition gate.
  `verdaccio-aws-s3-storage` MIT, `verdaccio-htpasswd` MIT (bundled),
  `verdaccio-openid` MIT.
- **S3 plugin.** `verdaccio-aws-s3-storage` **12.1.3** (npm `latest`,
  2026-10-15), repo `verdaccio/verdaccio-aws-s3-storage`, maintained by the
  Verdaccio core team, Node >= 24, **Verdaccio >= 7**, AWS SDK v3
  (`@aws-sdk/client-s3` 3.1097.0). Config: `bucket`, `keyPrefix`, `region`,
  `endpoint`, `s3ForcePathStyle`, `accessKeyId`, `secretAccessKey`,
  `tarballACL` (default `private`), `dynamoTableName` (`none` = keep registry
  DB — package list, server secret, tokens — in S3 instead of DynamoDB).
  Config values can name an environment variable (`bucket: AWS_S3_BUCKET`
  uses `$AWS_S3_BUCKET` when set). Not bundled in the official image.
- **Plugin vs Garage, known risks (read from the 12.1.3 tarball).**
  1. The S3 client is built without `requestChecksumCalculation`, so SDK
     defaults apply: CRC32 flexible checksums on every PUT. Third-party
     reports say Garage v2.2 rejected that. The Garage **S3-compatibility
     page does not list CRC32**. Garage v2.5.0 source
     `src/api/common/signature/checksum.rs` handles CRC32, CRC32C,
     CRC64NVME, SHA1, SHA256 and `STREAMING-UNSIGNED-PAYLOAD-TRAILER`.
     Mitigation: set `AWS_REQUEST_CHECKSUM_CALCULATION=WHEN_REQUIRED`
     and `AWS_RESPONSE_CHECKSUM_VALIDATION=WHEN_REQUIRED` in the pod env
     (JS SDK v3 and aws-cli copy-object). **k3d (PR B #65):** plugin
     PUTs **PASS with** `WHEN_REQUIRED`; diagnostic without it was
     **NOT RUN** (would risk the live registry) (row 25).
  2. Tarball uploads send `ACL: private` via `lib-storage` `Upload`.
     Garage returns 501 only for the `?acl` endpoints (`PutObjectAcl`).
     **k3d (PR B #65, row 26 PASS):** plugin sent `x-amz-acl: private`
     on PutObject; Garage accepted; `garage-0` logs had **0** HTTP 501
     in the window. S3 page/ACL endpoints 501-only still holds.
  3. With `dynamoTableName: none` the registry DB is JSON in the bucket, no
     locking. Safe for one writer; two replicas could race.
  4. **`S3DatabaseBucket.init()` swallows any `_getData()` error**
     (12.1.3 `lib/index.js` L43-53: missing bucket, short Garage
     outage, JSON parse error), then `_createData()` (~L140-160, async
     IIFE never awaited — unhandled rejection; whether it crashes the
     pod is UNVERIFIED) and `_putData()` (~L190-212) writes a **fresh
     empty db and a new JWT secret** to `verdaccio/verdaccio-s3-db.json`
     without waiting. A short S3 error at pod start can wipe the package
     list and invalidate CI/user tokens. `envFrom` (27.5) only covers a
     missing Secret. Decision 42 **reduces the start-time window**
     (source read, not run). If Node **exits** on that unhandled
     rejection, the kubelet restarts the **main** container and skips
     `wait-s3` (I-2 residual). **k3d (PR B #65):** Garage GetObject
     **404** surfaces as uncaught **`NotFound`** (not `NoSuchKey`);
     Node 24 **exits**. `wait-s3` therefore **seeds** a valid empty
     `db.json` on first boot (both prefixes empty) so `init()` reads
     it (Decision 42.6). Invalid JSON still wipes (row 47c PASS).
- **Official chart.** `verdaccio/charts` chart **7.0.0** (appVersion 7.0.0,
  2026-10-25, `https://charts.verdaccio.org`). Supports `serviceAccount`,
  Deployment `annotations`, `existingSecret`, `secretEnvVars`, `extraEnvVars`,
  `extraInitContainers`, `secrets.existingSecretHtpasswd`. Defaults:
  `persistence.enabled: true` (PVC), htpasswd at `/verdaccio/storage/htpasswd`.
- **Auth.** Built-in `htpasswd` plugin (bcrypt). `max_users: -1` disables
  self-registration (**intended:** HTTP `PUT /-/user` returns `409 user
  registration disabled`; users exist only as htpasswd lines, not via
  adduser). The JWT signing secret lives in the storage DB (S3 here).
  OIDC is third-party only: `verdaccio-openid` 0.19.0 (single maintainer,
  peer `verdaccio ^7.0.0-next-0`, but depends on the 6.x-line
  `@verdaccio/*` 8.x modules, and needs an extra token store — Redis, Mongo,
  DynamoDB or node-persist file) and `verdaccio-github-oauth-ui` 7.1.8
  (GitHub only, not Pocket ID).
- **Uplinks.** `uplinks.npmjs.url: https://registry.npmjs.org/`; per package
  pattern `proxy: npmjs` or no proxy. Cached uplink tarballs are written to
  the same store (S3).


## Options considered

### Deployment mechanism (owner chose Argo CD, then per-cluster in git)

1. **Terraform creates one Argo `Application` per cluster, gated by
   `verdaccio_enabled`.** The previous revision of this ADR. Rejected by
   The owner («1. Реалізовуємо цей варіант» picked option 2): it made Terraform
   the owner of an Application, a second pattern next to the ApplicationSet.
2. **`features.yaml` entry plus a per-cluster overlay in the ApplicationSet**
   (chosen). A merge generator: base `features.yaml`, override
   `features.<profile>.yaml`. Verdaccio is a normal entry with
   `enabled: "false"`; the k3d overlay turns it on. Cost: the generator
   changes for **every** app on every cluster, so the change must be proven
   zero-diff (Decision 31).
3. **`features.yaml` entry with `enabled: "true"` everywhere** (the
   Backstage way). Rejected: prod has no Garage and no Hetzner values yet.
4. **Terraform `helm_release`** (first draft). Overridden by the owner.

### How the cluster profile reaches the ApplicationSet

1. **Root-app Helm parameter.** Turn `argocd/bootstrap` into a Helm chart
   and pass `profile` from the root app. Rejected: the ApplicationSet is
   full of Go-template `{{ }}`, which Helm would try to render. Every
   expression would need escaping, a large diff to the file that every app
   depends on.
2. **Cluster label + `clusters` generator.** Terraform labels an in-cluster
   cluster Secret, and a matrix of `clusters` × merge reads
   `features.{{.metadata.labels.profile}}.yaml`. Rejected: the `clusters`
   generator emits its own `name` param (the cluster name), which collides
   with the `name` of every features entry; it also needs a new
   Terraform-owned Secret on prod. Much more moving parts than option 3.
3. **Kustomize profile directory, chosen by Terraform through the root app
   path** (chosen). `argocd/bootstrap` is the kustomize **base**
   (`kustomization.yaml` wrapping `applicationset.yaml`) whose
   ApplicationSet points the overlay child at `features.prod.yaml`.
   A **sibling** overlay `argocd/profiles/k3d/` has
   `resources: [../../bootstrap]` and JSON6902-patches that one path to
   `features.k3d.yaml`. Nested `argocd/bootstrap/profiles/k3d` with
   `resources: [../..]` does **not** build (kustomize cycle / load
   restrictor; reproduced with v5.7.0, the version Argo v3.2.6 bundles).
   Terraform sets the root app's `spec.source.path` to
   `argocd/profiles/<profile>` only when the profile is not `prod`.
   Prod and DR stay on `argocd/bootstrap`, so their Terraform objects
   do not change. Adding `kustomization.yaml` under `bootstrap` still
   changes the Argo **source type** from directory to kustomize
   (auto-detected; `root-app.yaml` has no explicit type).
4. **Derive the overlay from `var.env`.** Rejected: `env` is a DNS suffix and
   free-form per worker (`homelab-sandbox-101`), not a stable profile key.

### Chart source

1. **Own chart from a git path** (chosen, the owner Decision 5 kept): the
   features entry uses `sourceKind: directory`,
   `sourcePath: helm/charts/verdaccio`, and Argo renders it with Helm. No
   chart repo or OCI publishing is needed.
2. **Upstream `verdaccio/charts` 7.0.0 from `https://charts.verdaccio.org`.**
   It would fit the ApplicationSet `helm` kind. Rejected as before: its PVC
   has to be disabled, it wraps our config, it needs `fullnameOverride`, and
   it still does not install the S3 plugin.

### Storage

1. **`verdaccio-aws-s3-storage` on Garage (dev) / Hetzner (prod)** (chosen).
   Stateless pod, which is the purpose of ADR-025.
2. **Local filesystem on a PVC.** Rejected: it ties data to one node and
   makes ADR-025 pointless for its first consumer.
3. **Community S3 plugins.** Rejected: the core-team plugin is maintained
   and 7.x-compatible.

### Getting the plugin into the pod

1. **Own image `ghcr.io/vymarkov/verdaccio`** with the plugin baked in,
   digest-pinned (chosen).
2. **initContainer `npm install` at start.** Rejected: every start depends on
   npmjs and is not reproducible.

### Plugin `init()` wiping the S3 db (PR #63 re-review I-1)

1. **initContainer that waits for a readable store** (chosen, Decision 42).
   Narrows the **pod-start** window only. `--endpoint-url`, path-style
   under `HOME=/tmp`, fail-closed 404-with-objects (list `verdaccio/`
   **and** `verdaccio-backup/`), backups under `verdaccio-backup/`
   (outside `keyPrefix`). First boot (both prefixes empty): **seed**
   empty `db.json` (Garage 404 = `NotFound` on Node 24). Residual
   restarts/TOCTOU/corrupt JSON stay (I-2).
2. **Patch or fork `verdaccio-aws-s3-storage` 12.1.3** so `init()` rethrows
   on non-NoSuchKey errors. Rejected for v1: we would maintain a fork of
   a core-team plugin, `_createData`'s unawaited IIFE is still a bug, and
   we still need a wait for the bucket. Later option: an upstream PR.
3. **Pin an older plugin.** Rejected: 12.x is the line that supports
   Verdaccio >= 7.

### Authentication

1. **htpasswd from a Secret, `max_users: -1`** (chosen for v1).
   Registration via `PUT /-/user` is disabled; new users are htpasswd
   lines only (row 32).
2. **Pocket ID OIDC (`verdaccio-openid`).** Deferred (Decision 15).
3. **No auth.** Rejected: any tailnet device could publish or unpublish.


## Recommendation (accepted by the owner)

1. Verdaccio **7.0.2** with **`verdaccio-aws-s3-storage` 12.1.3** from our own
   digest-pinned image.
2. Packaged as **our own chart** `helm/charts/verdaccio`.
3. Deployed by **Argo CD** through the existing ApplicationSet: a
   `features.yaml` entry **`app-verdaccio`** with `enabled: "false"`,
   switched on per cluster by the overlay `features.<profile>.yaml`. Only the
   k3d overlay enables it in this PR.
4. Runs in **`platform-apps`**.
5. Terraform keeps everything per-env or secret, gated by
   **`verdaccio_enabled`** (default `false`): `verdaccio-s3`,
   `verdaccio-htpasswd`, the ConfigMap `verdaccio-public`, the Tailscale
   Ingress, the NetworkPolicy and the outputs. Terraform creates **no**
   Application.
6. Reloader restarts the Deployment when a Terraform Secret or ConfigMap
   changes. The ApplicationSet template already ignores Reloader's
   pod-template annotation, so self-heal does not undo it.
7. Auth is htpasswd only. `@vymarkov/*` is local-only; everything else is
   proxied to npmjs and cached.
8. An initContainer (`wait-s3`) **reduces the start-time window** in which
   plugin `init()` can wipe `verdaccio-s3-db.json` (Decision 42). It does
   not close the window (Negative 18 / I-2).

## Decisions

### Made by the owner earlier (kept)

1. **Namespace.** Verdaccio runs in `platform-apps`. `verdaccio-s3` lives
   there, so the existing ADR-019 Reloader exception covers it. Garage stays
   in `garage`.
2. **Split with ADR-025.** Garage stays generic. Everything
   Verdaccio-specific (`verdaccio-s3`, the bucket, its key) belongs to this
   ADR.
3. **Restart on Secret change via Reloader**, modelled on Backstage, with a
   test that changes `verdaccio-s3` and checks that the pod restarts.
4. **No key rotation in v1.**
5. **Own chart** under `helm/charts/verdaccio`, written from scratch. Any
   change under `helm/charts/**` bumps the `Chart.yaml` `version`.
   *Amended by Decision 9:* the chart is deployed by Argo CD through the
   ApplicationSet (`sourceKind: directory`), not by `helm_release` and not
   by a Terraform-created Application.
6. **Zero diff when `verdaccio_enabled = false`** on every root module.
   *Extended by Decision 31:* the generator change must also leave every
   existing Application unchanged on prod and DR.
7. **Cross-namespace S3 needs `allow-s3-from-platform-apps`.** Deny is not
   enforced on k3d and is not claimed as verified.
8. **Tests only on `homelab-sandbox` (worker `homelab-sandbox-101`).** Only
   The owner plans or applies prod and DR.


### Made by the owner on 2026-10-31

9. **Deploy via Argo CD, enabled per cluster in git** («Все як рекомендуюєш
   але деплоїти через argocd», then «1. Реалізовуємо цей варіант»). The
   workload is a generated Application `app-verdaccio` from the ApplicationSet
   `homelab`. Per-cluster on/off lives in `argocd/config/features.<profile>.yaml`.
   There is no Terraform `helm_release` and no Terraform-created Application.
   Mechanism: Decisions 20–31.
10. **Terraform owns `verdaccio-s3`** (not a SopsSecret). Its values are
    Garage outputs on dev and Hetzner values on prod. A SopsSecret would
    have to carry different values per cluster, which a git entry cannot do
    without one encrypted file per profile.
11. **Shared Garage bootstrap key in v1.** A per-bucket key is a follow-up
    when a second consumer appears.
12. **Own image `ghcr.io/vymarkov/verdaccio`** with the S3 plugin baked in,
    digest-pinned, built by GitHub Actions.
13. **CI reaches the tailnet-only registry through `tailscale/github-action`**
    with an ephemeral tagged auth key, only in workflows that publish or
    install. No public Ingress.
14. **`$authenticated` for both read and publish** in v1.
15. **OIDC later.** It needs an ADR-026 amendment after a k3d spike of
    `verdaccio-openid` with 7.x. v1 creates no Pocket ID group or client.
16. **Local-only scope `@vymarkov/*`.**
17. **Cache npmjs tarballs in S3 (`cache: true`).** Watch the Garage `data`
    volume (10Gi on k3d): npmjs tarballs will grow it, and the volume size
    is a chart value to raise if needed.
18. **Prod later.** This PR ships `verdaccio_enabled = false` everywhere
    except `examples/complete`, and `features.prod.yaml` stays `[]`.
    Enabling prod is the owner's separate step: Hetzner bucket + keys +
    `verdaccio_enabled = true` (Terraform, first), then an `app-verdaccio`
    entry in the prod overlay (git, second). See follow-up 2 for DR.
19. **90-day JWT** (`security.api.jwt.sign.expiresIn: 90d`) for tokens
    that an **existing** htpasswd user already holds in `db.json`.
    Users themselves are **not** created by `npm login` / `npm adduser`
    (Decision 34 / 41, `max_users: -1`). Minting a **new** JWT through
    the Tailscale Ingress is **OPEN** (Decision 38.6).

### Design (this ADR)

20. **Terraform flag and scope.**
    1. `variable "verdaccio_enabled"` (bool, default `false`) lives in
       `terraform/verdaccio.tf`. It gates **only** Terraform objects:
       `verdaccio-s3`, `verdaccio-htpasswd`, the ConfigMap `verdaccio-public`,
       the **Tailscale Ingress**, the **NetworkPolicy** and the output.
       Ingress and NetworkPolicy are **not** in the Helm chart (PR B #65).
       It does not create or touch any Argo object.
    2. It is wired through `examples/complete` (`true` on k3d). `examples/disaster-recovery`
       is not wired in v1.
    3. A `precondition` on `kubernetes_secret_v1.verdaccio_s3` fails the plan
       when `verdaccio_enabled && !argocd_enabled`. Without Argo nothing
       would run the workload.
    4. No new `kubernetes_manifest`, so the Application CRD plan problem
       (F8) gets no new consumer. The `just provision` staging is unchanged.
21. **The ApplicationSet merge generator** (`argocd/bootstrap/applicationset.yaml`).
    Only `spec.generators` changes; `template`, `templatePatch`, `syncPolicy`,
    `goTemplate*` stay byte-identical.
    ```yaml
    generators:
      - merge:
          mergeKeys: [name]
          generators:
            - git:                                   # base: every app, every cluster
                repoURL: https://github.com/vymarkov/k8s-homelab.git
                revision: HEAD
                files:
                  - path: argocd/config/features.yaml
            - git:                                   # overlay: index 1, patched per profile
                repoURL: https://github.com/vymarkov/k8s-homelab.git
                revision: HEAD
                files:
                  - path: argocd/config/features.prod.yaml
        selector:                                    # moved here: filters the merged result
          matchLabels:
            enabled: "true"
    ```
    1. The selector moves from the git child to the merge entry (F8a.4).
       Left on the base child, it would drop `app-verdaccio` before the
       overlay could switch it on.
    2. Merge on `name` only. `name` is top-level, so the goTemplate limit on
       nested merge keys does not apply.
    3. One level of nesting (merge of two git generators), within Argo's
       limit for combination generators.
22. **The `app-verdaccio` entry and the overlay files.**
    1. Appended to `argocd/config/features.yaml`:
       ```yaml
       - name: app-verdaccio
         enabled: "false"          # per cluster: features.<profile>.yaml
         autoSync: "true"
         sourceKind: directory
         sourcePath: helm/charts/verdaccio
         namespace: platform-apps
         createNamespace: "false"  # Terraform owns platform-apps (ADR-019)
         wave: "10"
       ```
       Every field the template reads is present, so `missingkey=error`
       cannot fire. `wave` follows the Backstage app; it does not order
       generated Applications (no Progressive Syncs, `features.yaml` header).
    2. `argocd/config/features.prod.yaml` contains `[]` plus a header
       comment. It is used by prod **and** DR (they share the root app path).
       It is an explicit file, not a missing path, so correctness does not
       depend on how the repo-server treats a path with no match (F8a.3).
    3. `argocd/config/features.k3d.yaml`:
       ```yaml
       - name: app-verdaccio
         enabled: "true"
       ```
    4. **Overlay rule:** an overlay entry may set `name` (required),
       `enabled` (required), and optional `valueFiles` (list of
       basenames under the app’s base `valuesPath`). Everything else
       stays in the base, so overlays cannot change chart version,
       `sourcePath`, or wave. Helm apps always load
       `$values/{{valuesPath}}/{{valueFile}}` from the base, then each
       overlay `valueFiles[]` entry in order as
       `$values/{{valuesPath}}/<basename>`; later files override
       earlier on conflicts. Directory / non-helm `sourceKind` apps
       must not set `valueFiles` (CI fails). Enforced by
       `scripts/check-features-overlays.sh`; ApplicationSet
       `templatePatch` in `argocd/bootstrap/applicationset.yaml`
       builds `helm.valueFiles` as the base file then the overlay
       list (Decision 31.1).
    5. A name in an overlay that is not in the base is dropped silently by
       Argo (F8a.1). The check script fails on it, so a typo is a CI error,
       not a silent no-op.
23. **How the profile reaches the ApplicationSet** (Option 3).
    1. New `argocd/bootstrap/kustomization.yaml`:
       `resources: [applicationset.yaml]`. Nothing else, so the rendered
       ApplicationSet is the same object (comments dropped; Decision 31.2.4);
       this is checked offline (Decision 31.2). **Merge = deploy:** prod and
       DR keep `spec.source.path: argocd/bootstrap`, but Argo auto-detects
       kustomize once that file exists (`root-app.yaml` has no explicit
       source type). That directory-to-kustomize switch is a named risk
       (Negative 17) and is the point of the pre-merge
       `argocd app manifests --revision <branch>` / post-merge
       `argocd app get root` sourceType check (Decision 31.6).
       `argocd app diff` does not show comments or source type.
    2. New **sibling** overlay `argocd/profiles/k3d/kustomization.yaml`
       (not nested under `bootstrap`; a child with `resources: [../..]`
       hits a kustomize cycle / load restrictor):
       ```yaml
       apiVersion: kustomize.config.k8s.io/v1beta1
       kind: Kustomization
       resources:
         - ../../bootstrap
       patches:
         - target: { group: argoproj.io, kind: ApplicationSet, name: homelab }
           patch: |-
             - op: test
               path: /spec/generators/0/merge/generators/1/git/files/0/path
               value: argocd/config/features.prod.yaml
             - op: replace
               path: /spec/generators/0/merge/generators/1/git/files/0/path
               value: argocd/config/features.k3d.yaml
       ```
       JSON6902 `test` still fails the build if generators are reordered
       (verified offline with kustomize v5.7.0 / v5.7.1). **Pin:
       kustomize 5.7.0** — Argo CD v3.2.6 bundles 5.7.0; this ADR's
       cycle/test-op checks used 5.7.0 and 5.7.1. **#64** (`138cf779`)
       pins CI kustomize **5.7.0** (`homepage-checks.yaml`).
    3. New variable `argocd_features_profile` (string, default `"prod"`,
       validation `contains(["prod", "k3d"], ...)`) in `terraform/argocd.tf`.
       The root app manifest becomes
       `yamldecode(file(root-app.yaml))` when the profile is `prod`, else the
       same object with `spec.source.path =
       "argocd/profiles/${var.argocd_features_profile}"`. For `prod`
       the HCL value is exactly today's (`path: argocd/bootstrap`), so the
       prod and DR root apps show no Terraform diff.
    4. `examples/complete` sets `argocd_features_profile = "k3d"`. Every k3d
       worker gets the same profile; `var.env` stays a DNS suffix only.
    5. Break-glass `kubectl apply -f argocd/root-app.yaml` still gives the
       prod profile. On k3d, re-run `just provision` instead (or patch the
       path); `argocd/root-app.yaml` gets a comment saying so.
24. **Ownership and how the change ships.**
    1. The root Application object is Terraform-owned (`kubernetes_manifest`
       from `argocd/root-app.yaml`). The ApplicationSet, `features*.yaml`,
       the kustomizations and the chart are git-owned.
    2. **Prod and DR need no `terraform apply` for the generator change.**
       After merge, the root app (path `argocd/bootstrap`, `HEAD`,
       auto-sync) renders the new kustomization and applies the new
       ApplicationSet within the poll interval. **#64 is merged** at
       **14:19 WET** on 2026-10-31 as `138cf779` (head `91e44b1d`);
       k3d zero-diff is recorded (rows 12/16/17/18). Rows 10/11 are
       **due**, owner-only, UNVERIFIED. Rows 44–45 are historical,
       UNVERIFIED. This ADR does not claim prod or DR state.
    3. Prod/DR `terraform plan` after the merge should show no changes
       (new variables only have defaults). The owner runs it, nobody else
       (rows 10/11: **due**, UNVERIFIED).
    4. k3d needs `terraform apply` (the root path changes to
       `argocd/profiles/k3d`, and the Verdaccio Secrets are created).
25. **Chart source and the version-bump rule.**
    1. Argo reads `helm/charts/verdaccio` at the ApplicationSet's
       `targetRevision` (`HEAD`) and renders whatever is there. The
       `Chart.yaml` `version` does **not** select what Argo deploys.
    2. `check-helm-charts` applies unchanged: lint, template, and a version
       bump for every change to a chart that exists on master.
    3. The bump stays mandatory (owner Decision 5) but is bookkeeping (Argo
       UI `helm.sh/chart` label, review). It does not gate rollout.
26. **Values and `publicUrl`.**
    1. The chart's own `values.yaml` holds everything: the image digest,
       `config.yaml`, resources, probes, securityContext, the Reloader
       annotation and the Secret/ConfigMap names. A directory source gets no
       Helm parameters from the ApplicationSet, and none are needed.
    2. The only per-env value, the public URL, comes from a Terraform
       ConfigMap `verdaccio-public` (key `VERDACCIO_PUBLIC_URL` =
       `https://verdaccio${local.ts_suffix}.<tailnet>.ts.net`), the
       `backstage-public` pattern. The pod reads it with `envFrom`.
    3. There is no `argocd/apps/verdaccio/values.yaml`.
    4. Nothing secret is ever in values or in git.
27. **Terraform Secrets and the Argo-managed pod: wiring, ordering, guard.**
    1. `verdaccio-s3`, `verdaccio-htpasswd` (Secrets) and `verdaccio-public`
       (ConfigMap) are Terraform resources in `platform-apps` with fixed
       names, gated by `verdaccio_enabled`.
    2. The chart references them by name (`envFrom` and a `secret` volume),
       **not** `optional`: a registry without storage or users must not
       start.
    3. **Ordering on k3d, fresh cluster only:** `just provision` stage 1
       (`argocd_root_app_enabled=false`) already creates the Secrets and
       ConfigMap, before the root app exists, so before `app-verdaccio`
       can sync. Optional: `kubernetes_manifest.argocd_root` `depends_on`
       those objects so a later full apply cannot race on greenfield.
       **Existing cluster:** a PR B merge to `HEAD` lets Argo sync
       `app-verdaccio` before Terraform creates `verdaccio-s3`,
       `verdaccio-htpasswd` and `verdaccio-public`. That is the 27.5
       failure mode, not a fresh-cluster ordering guarantee.
    4. **Ordering on prod (later):** Terraform first, git overlay second
       (Decision 18).
    5. **Overlay on, Secrets missing** (wrong order, existing-cluster PR B
       merge, or `verdaccio_enabled` forgotten): Argo creates the
       Deployment; **k3d (PR B #65, row 36)** the pod stayed in
       **`FailedMount`** (`secret "verdaccio-htpasswd" not found`) —
       volume mount fails **before** `CreateContainerConfigError`. The
       app is not Healthy. Nothing is written to S3. Targeted Terraform
       apply of the four objects recovered; then Synced/Healthy.
    6. **Overlay off, Secrets present:** harmless; the Ingress has no
       backend.
    7. **Guard:** a Terraform `check "verdaccio_profile"` block in
       `verdaccio.tf` reads
       `yamldecode(file("${path.module}/../argocd/config/features.${var.argocd_features_profile}.yaml"))`
       and warns when "overlay enables `app-verdaccio`" differs from
       `var.verdaccio_enabled`. A `check` block creates no resource, so it
       keeps zero diff. It reads the local checkout, while Argo reads `HEAD`,
       so it catches wiring mistakes, not merge timing. Warning vs. error:
       follow-up 3.
    8. Argo never owns or prunes these objects: they carry no Argo tracking
       label or annotation. ADR-003 holds: one owner per object.
    9. **Garage bucket Job vs Verdaccio start.** `garage-ensure-buckets` is
       a Helm post-install/post-upgrade hook
       (`helm/charts/garage/templates/bucket-job.yaml`). Terraform
       `helm_release` waits for that hook, so a successful Garage apply
       means the `verdaccio` bucket exists before TF returns. Remaining
       race: on an existing cluster Argo can start the Verdaccio pod
       while a Garage upgrade Job is still running, or before TF has
       applied an updated `object_storage_buckets` list. **`envFrom` does
       not cover this:** if Verdaccio starts while S3 is unreachable,
       plugin `init()` can write an empty `verdaccio-s3-db.json` (plugin
       risk 4). Decision 42 **reduces the start-time window**
       (`wait-s3`); it does not close it (Negative 18). Row 46 is
       "bucket exists before Healthy"; row 47 is the k3d wipe window
       (a/b/c).
28. **Reloader.**
    1. The chart `values.yaml` sets on the **Deployment metadata**
       (Backstage model, F7):
       `secret.reloader.stakater.com/reload: "verdaccio-s3,verdaccio-htpasswd"`
       and `configmap.reloader.stakater.com/reload: "verdaccio-public"`.
    2. `reloadOnCreate: true` rolls the pod when an object is created after
       the Deployment. That is harmless: the pod cannot start without them.
    3. The `ignoreDifferences` rule for
       `reloader.stakater.com~1last-reloaded-from` on Deployments is
       **inherited** from the ApplicationSet template (F8, verified on
       `master`). Nothing Verdaccio-specific is added.
    4. The chart-owned ConfigMap `verdaccio-config` restarts the pod through
       a `checksum/config` pod annotation, not Reloader.
    5. **k3d secret-change test (row 31):** `kubectl patch` of
       `verdaccio-s3` data, **not** a full `examples/complete` apply —
       that hits a server-side apply conflict on `argocd/root`. Reloader
       still rolled the pod (`last-reloaded-from` SECRET `verdaccio-s3`).
29. **Turning the app off, and finalizers.**
    1. The ApplicationSet template has no finalizer, and
       `preserveResourcesOnDeletion: true` is set for the whole ApplicationSet.
       In Argo v3.2.6 that policy only stops the render step adding
       `resources-finalizer` when the template has none
       (`applicationset/utils/utils.go`); the controller does **not**
       strip a finalizer before delete. `templatePatch` runs after
       rendering, so a per-app finalizer for `app-verdaccio` **could**
       be added. We still do not add one: (a) stay consistent with the
       existing soft-stop policy (`argocd/root-app.yaml`: disable via
       features, do not cascade-delete); (b) a resources-finalizer on
       Applications hangs Terraform destroy after Helm removes the Argo
       controller (same root-app comment).
    2. So when an overlay flips `app-verdaccio` to `"false"` (or drops the
       entry), the ApplicationSet deletes the Application and **orphans**
       the Deployment, Service, ConfigMap and ServiceAccount, which keep
       running unmanaged. This is the existing "soft-stop" policy
       (`argocd/root-app.yaml` comment). Data is in S3, so nothing is lost.
    3. Full removal is a manual step:
       `kubectl -n platform-apps delete deploy,svc,cm,sa -l app.kubernetes.io/name=verdaccio`
       (fixed label, Decision 35.12), then Terraform with
       `verdaccio_enabled = false`.
    4. If Terraform removes the Secrets while the orphaned pod still runs,
       the pod keeps working until it restarts, then fails. Do the
       `kubectl delete` first.
30. **Target revision and pre-merge testing.**
    1. No new knob. `app-verdaccio` follows the ApplicationSet:
       generator `revision: HEAD`, template `targetRevision: HEAD`. Merge to
       `master` = deploy wherever the overlay enables it.
    2. **PR A (#64) is on `master`** at `138cf779` (head `91e44b1d`),
       merged 2026-10-31 **14:19 WET**.
       `argocd/profiles/k3d` exists on `master`. How PR A was tested
       on k3d (rows 12/16): pin **both git generator `revision`s** to
       the PR A SHA (or throwaway); leave template
       `targetRevision: HEAD`. Pinning `targetRevision` would change
       every Application spec. The first throwaway commit `9c906c15`
       (13:32 WET) also pinned template `targetRevision`; `08751701`
       (13:33 WET) put it back to `HEAD`. Profile is a module argument
       `argocd_features_profile = "k3d"` in `examples/complete/main.tf`
       (**not** `TF_VAR_argocd_features_profile`). `env` must match
       `just provision` (`ENV`, else `$HOSTNAME`; on this worker
       `homelab-sandbox-101`). Two commands, not a pipe:
       `eval "$(just k3d-env)"`
       `TF_CLI_ARGS='-var=env=homelab-sandbox-101' terraform -chdir=examples/complete plan`
       `TF_CLI_ARGS='-var=env=homelab-sandbox-101' terraform -chdir=examples/complete apply`.
       `just provision` overwrites `TF_CLI_ARGS` to `-var=env=<env>`
       only. **PR B** still uses a throwaway: pin both generator
       `revision`s **and** template `targetRevision`s so Verdaccio
       deploys from that SHA.
31. **Zero diff for existing apps (the main risk) and how it is proven.**
    1. **CI check** `scripts/check-features-overlays.sh` (yq only, offline):
       1. every `argocd/config/features.*.yaml` is a YAML list;
       2. every overlay entry has keys `name` and `enabled`, plus
          optional `valueFiles`; `enabled` is `"true"` or `"false"`;
          `valueFiles` if present is a list of non-empty basenames
          (no slashes) that exist under the base entry’s `valuesPath`
          (directory / non-helm entries must not set `valueFiles`);
       3. every overlay `name` exists in `features.yaml`;
       4. names are unique in the base and in each overlay (a duplicate
          would fail the whole ApplicationSet, F8a.2);
       5. the effective enabled set per profile
          (`base * overlay` by `name`, then `enabled == "true"`) is printed,
          and for `prod` it must equal the base enabled set.
    2. **Before/after render** (offline, part of the same script with a
       `--against origin/master` mode):
       1. "Before" = `git show origin/master:argocd/config/features.yaml`
          filtered by `enabled == "true"`.
       2. "After" = `kustomize build argocd/bootstrap` (and
          `argocd/profiles/k3d`), take the merge generator's file
          paths, emulate merge + selector with yq.
       3. Assert: prod "after" == "before" item-for-item (all fields,
          sorted by `name`). k3d "after": **PR A (#64, on `master`)**
          == "before"; **PR B** == "before" + `app-verdaccio` only.
       4. Assert: `kustomize build argocd/bootstrap` and
          `git show origin/master:argocd/bootstrap/applicationset.yaml` are
          equal (`yq -P 'sort_keys(..)'`) **except** `.spec.generators`
          **and YAML comments** (kustomize drops master's header comments).
          Same template + same params ⇒ same Applications.
       5. Render every enabled item through the existing Go renderer
          (`scripts/homepage-appset-render` / `scripts/check-homepage-appset.sh`).
          That script renders only `.spec.templatePatch`, so this step
          checks **param equality**, not a full Application render. Full
          specs are row 17 / Decision 31.6.
    3. **k3d row** (`homelab-sandbox-101`, Decision 30.2).
       **Post-merge (2026-10-31, ADR head `17522a2e`, master
       `138cf779`, relayed):** sandbox root on
       `argocd/bootstrap@HEAD` already runs the merge generator
       (`features.yaml` + `features.prod.yaml`, mergeKeys `[name]`,
       `ErrorOccurred=False`, 17 apps + root Synced/Healthy). Row 16
       with **no pin**: patch root path to `argocd/profiles/k3d`
       (overlay `features.k3d.yaml`); `ErrorOccurred=False`; 18 names
       identical before/after (17 apps + root); full generated-app
       specs identical; only the root path changed; revert to
       `argocd/bootstrap`; Synced/Healthy. **Throwaway / pin (row 16
       earlier):** pin both git generator `revision`s, keep
       `targetRevision: HEAD`. **PR B** still pins generator
       `revision`s **and** `targetRevision`. `argocd --core` needs
       kube-context namespace `argocd`.
       1. snapshot `kubectl -n argocd get applications -o json` (**full
          spec** plus annotations; sort objects by `metadata.name`,
          because merge-generator output order is random);
       2. apply or patch the profile root path (`argocd/profiles/k3d`);
          wait for root and the ApplicationSet to reconcile;
       3. snapshot again (full specs, sorted by name);
          ApplicationSet condition `ErrorOccurred` is `False`.
          **PR A:** zero new Applications (identical to the pre-change
          list). **PR B only:** the diff is exactly one new Application
          `app-verdaccio`.
       4. `argocd appset generate` `--core` (context namespace
          `argocd`) of `/tmp/adr026/appset-prod.yaml` (row 17).
          Post-merge generate (CLI v3.2.6, relayed): empty overlay 17
          = live; overlay `{name: app-homepage, enabled: "true"}` 17
          names, specs identical; unknown name dropped exit 0;
          duplicate exit 20.
    4. **Failure behaviour (row 18).** Live controller on the
       throwaway at `f0387223` (relayed):
       `ErrorOccurred=True | error getting param sets by merge key: the parameters from a generator were not unique by the given mergeKeys, Merge requires all param sets to be unique. Duplicate key was {"name":"app-homepage"}`
       (`ParametersGenerated=False` and `ResourcesUpToDate=False`,
       same message). Generate-only at `91e44b1d` (relayed): exit 20,
       same Duplicate key, ApplicationSet never applied. If the
       generator instead produced *fewer* apps,
       `preserveResourcesOnDeletion` keeps the workloads running, and
       a revert re-adopts them.
    5. With `verdaccio_enabled = false`, Terraform creates none of: both
       Secrets, `verdaccio-public`, the Ingress, the NetworkPolicy, the
       `homepage_annotations` use, any `random_*`. `verdaccio_url` is `null`.
       The `check` block creates nothing.
    6. **owner-only prod/DR checks (rows 10/11, 44–45).** #64 merged
       at **14:19 WET** on 2026-10-31 as `138cf779` (head `91e44b1d`).
       Merge of PR A **is** the intended prod/DR rollout (Decision
       24.2). **This ADR does not claim prod or DR state.** Rows
       44–45 are **historical** (the pre-merge read-only procedure:
       `argocd app diff` / `manifests` / `appset generate` against
       the PR-A branch). They were **not recorded as done** before
       the merge; status UNVERIFIED. Rows 10–11 are **now due**,
       owner-only, UNVERIFIED (`terraform plan`, ApplicationSet
       conditions, full Application specs, `argocd app get root`).
       Path stays `argocd/bootstrap`.

32. **Storage source** (in `verdaccio.tf`).
    1. When `object_storage_enabled = true`:
       1. Endpoint, region and keys come from the Garage outputs.
       2. The bucket is `var.verdaccio_bucket` (default `"verdaccio"`), with
          path-style on.
       3. A `precondition` fails the plan if the bucket is not in
          `var.object_storage_buckets`. Only the **plural** list counts.
          Singular `var.object_storage_bucket` is the Garage bootstrap
          bucket (ADR-025) and does not satisfy this check.
    2. When `object_storage_enabled = false`:
       1. The values come from `verdaccio_s3_endpoint`, `_region`,
          `_bucket`, `_access_key_id` and `_secret_access_key` (sensitive).
       2. A `precondition` requires all of them when `verdaccio_enabled`.
33. **Secret `verdaccio-s3`.**
    1. It is an ADR-005 exception, like `backstage-github`.
    2. Keys: `AWS_S3_ENDPOINT`, `AWS_DEFAULT_REGION`, `AWS_S3_BUCKET`,
       `AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY`.
    3. `config.yaml` names these variables (plugin env substitution), so no
       secret is rendered into the ConfigMap. A static check (CI / chart
       test) asserts those names match the `verdaccio-s3` keys above. If
       an env var is unset the plugin falls back **silently** to the
       literal string (bucket named `AWS_S3_BUCKET`; 12.1.3
       `lib/index.js` ~L911-918). Non-optional `envFrom` (35.5) is the
       runtime cover.
    4. Never set `DEBUG=verdaccio:*` (or any `DEBUG` that enables the
       plugin logger) on this pod: it prints resolved env values,
       secrets included.
34. **Secret `verdaccio-htpasswd`.**
    1. It is an ADR-005 exception, built from the sensitive variable
       `verdaccio_htpasswd`, which holds pre-built bcrypt lines (generated
       offline with `htpasswd -nbB`).
    2. The variable is stored SOPS-encrypted. Terraform does not hash,
       because `bcrypt()` re-salts on every plan.
    3. The Secret is mounted read-only at `/verdaccio/auth/htpasswd`.
    4. User **`ci`** (and any human) is a bcrypt line in this Secret,
       generated offline (`htpasswd -nbB`) and applied by Terraform.
       **`npm adduser` / HTTP registration is not available**
       (`max_users: -1`, `PUT /-/user` → `409 user registration
       disabled`). New users are added only by editing
       `verdaccio_htpasswd` and applying Terraform (Reloader rolls the
       pod, row 32).
35. **Chart `helm/charts/verdaccio` 0.1.0** (appVersion 7.0.2).
    1. Names are fixed (`verdaccio`, `verdaccio-config`), not derived from
       `.Release.Name`. Argo uses the Application name `app-verdaccio` as
       the Helm release name; the fixed names keep the objects
       ADR-019-compliant regardless.
    2. `Deployment` `verdaccio`: `replicas: 1`, `strategy: Recreate` (the
       S3 registry DB has no locking). **`enableServiceLinks: false`:**
       Kubernetes otherwise injects `VERDACCIO_PORT=tcp://…` from Service
       `verdaccio`; Verdaccio 7.0.2 treats `VERDACCIO_PORT` as the listen
       address (k3d, PR B #65).
    3. `ServiceAccount` `verdaccio` with `automountServiceAccountToken:
       false`; Deployment `serviceAccountName: verdaccio`. Decision 29
       deletes this SA on full removal.
    4. Image `ghcr.io/vymarkov/verdaccio@sha256:…`.
    5. `envFrom` `verdaccio-s3`. Env vars:
       `AWS_REQUEST_CHECKSUM_CALCULATION=WHEN_REQUIRED`,
       `AWS_RESPONSE_CHECKSUM_VALIDATION=WHEN_REQUIRED`, and `envFrom`
       ConfigMap `verdaccio-public` (`VERDACCIO_PUBLIC_URL`, Decision 26).
       Both `envFrom` references are non-optional.
    6. `ConfigMap` `verdaccio-config`, with a `checksum/config` pod
       annotation.
    7. Reloader annotation on the Deployment metadata (Decision 28).
    8. Probes `GET /-/ping` on port 4873.
    9. Non-root UID 10001, `allowPrivilegeEscalation: false`, drop ALL
       capabilities, `readOnlyRootFilesystem: true`, `emptyDir` for
       `/verdaccio/storage` and `/tmp`. `wait-s3` uses the same
       securityContext and mounts `/tmp`.
    10. `Service` `verdaccio`, ClusterIP, port 4873.
    11. Requests `50m`/`128Mi`, limit `512Mi` (an estimate).
    12. Labels `app.kubernetes.io/name: verdaccio`. The NetworkPolicy
        selects on this label, not on `instance`.
    13. No hooks, no CRDs, no RBAC. **No Ingress, no NetworkPolicy** in
        the chart (Decision 20 / 38 / 39; Terraform).
    14. **AGENTS.md shared-namespace checklist:** the Argo entry cannot
        set `serviceAccount.name` because this is `sourceKind: directory`
        (chart hard-codes the SA). Accepted deviation; PR B records it
        on the AGENTS.md exception lines (Rollout 4.8).
    15. InitContainer `wait-s3` from Decision 42 (Python 2.7 aws-cli
        image, **no jq**; first-boot **seed** of empty `db.json` when
        both prefixes are empty). Same 35.9 securityContext, `HOME=/tmp`
        on the `/tmp` emptyDir, resources 50m/128Mi request and 256Mi
        limit. Pod-level **`enableServiceLinks: false`** (35.2) applies
        to init and main.
36. **Image.** `images/verdaccio/Dockerfile`:
    `FROM verdaccio/verdaccio:7.0.2@sha256:5623458a61100ff2c89526752e8ea2db58ae2d494fa202c18bf4a508ec46892c`
    plus `verdaccio-aws-s3-storage@12.1.3` in the plugins directory.
    Intended GHA YAML lives under **`docs/ci/`** until a
    **workflow-scoped** token can write `.github/workflows/` (this PAT
    cannot). Chart `values.yaml` currently pins a **local amd64** digest
    (`sha256:e53b42fd6a5c623f0b4d1fe32db8a891f43c8a864670e630c89f6832eaf8fa93`,
    row 20 FAIL/partial: GHCR publish denied, no arm64 index). Re-pin
    the digest after CI publishes to GHCR.
37. **`config.yaml` (v1).**
    ```yaml
    storage: /verdaccio/storage        # emptyDir; data is in S3
    plugins: /verdaccio/plugins
    store:
      aws-s3-storage:
        bucket: AWS_S3_BUCKET
        region: AWS_DEFAULT_REGION
        endpoint: AWS_S3_ENDPOINT
        accessKeyId: AWS_ACCESS_KEY_ID
        secretAccessKey: AWS_SECRET_ACCESS_KEY
        s3ForcePathStyle: true
        keyPrefix: verdaccio/
        dynamoTableName: none
    auth:
      htpasswd:
        file: /verdaccio/auth/htpasswd
        max_users: -1   # intended: no HTTP adduser; htpasswd-only users
    uplinks:
      npmjs:
        url: https://registry.npmjs.org/
        cache: true
    packages:
      '@vymarkov/*':
        access: $authenticated
        publish: $authenticated
        unpublish: $authenticated
      '**':
        access: $authenticated
        publish: $authenticated
        proxy: npmjs
    security:
      api:
        jwt:
          sign: { expiresIn: 90d }
    server:
      keepAliveTimeout: 60
    log: { type: stdout, format: json, level: info }
    ```
    `@vymarkov/*` has no `proxy`, so a public package can never shadow ours
    (dependency confusion). `'**': publish: $authenticated` means any
    htpasswd user can publish unscoped names that shadow npmjs for
    consumers. v1 keeps Decision 14 (`$authenticated` for read and
    publish). Follow-up 4 recommends `publish: $nobody` on `'**'`.
38. **Exposure.**
    1. Terraform creates `kubernetes_ingress_v1` `verdaccio`, class
       `tailscale`, host `verdaccio${local.ts_suffix}`.
    2. Its annotations are
       `merge(local.tailscale_ingress_annotations, local.homepage_annotations["verdaccio"])`,
       and the backend is Service `verdaccio:4873` (fixed name, Decision 35).
    3. A new `homepage_annotations` entry is added (group Tools), covered by
       `scripts/check-homepage-tf.sh`.
    4. There is no Terraform dependency on the workload. Until Argo has
       synced the Service, the Ingress has no backend (transitional only).
    5. No public exposure.
    6. **OPEN (PR B #65 finding; no decision here):** Tailscale Ingress
       sends `X-Forwarded-For`. The chart does **not** set
       `server.trustProxy`. PR B reported that express-rate-limit
       trips on the **login PUT** via that Ingress; in-cluster /
       port-forward worked. Leave `trustProxy` unset until the owner
       decides (follow-up 6). Do not assume CI `npm login` over the
       tailnet hostname works.
39. **NetworkPolicy.**
    1. `verdaccio_allow_ingress` allows `tailscale-system` → TCP 4873 to
       `app.kubernetes.io/name=verdaccio`.
    2. It is gated on `network_policies_enabled && verdaccio_enabled`.
    3. The existing `allow-s3-from-platform-apps` is reused. It is an
       **Ingress** policy on Garage pods for TCP **3900** from the
       `platform-apps` namespace (any pod). `wait-s3` shares the
       Verdaccio pod network, so that from-rule covers the initContainer
       the same as the main container. Rechecked against
       `terraform/object-storage.tf` on this branch.
    4. No egress policy on `platform-apps` (nothing extra for `wait-s3`).
40. **Outputs.** `verdaccio_url` (`null` when off).
41. **CI tokens.** User `ci` is **not** registered through Verdaccio.
    It is a bcrypt line in Terraform Secret `verdaccio-htpasswd`
    (Decision 34): offline `htpasswd -nbB`, SOPS `verdaccio_htpasswd`,
    `terraform apply`. `max_users: -1` disables HTTP adduser;
    `npm adduser` and first-time `npm login` for a **new** name are
    **not available** (`PUT /-/user` → `409`). A 90-day JWT, once
    minted for that existing user, is stored as a GitHub Actions
    secret; Decision 13 (GHA Tailscale) is how CI **uses** the
    registry, not how the user is created. Whether `npm login` for
    `ci` works **through the Tailscale Ingress** is **OPEN**
    (Decision 38.6).
42. **Reduce the start-time window where plugin `init()` can wipe the
    S3 db** (plugin risk 4 / I-2). This does **not** close the window.
    The chart adds an **initContainer** `wait-s3`.
    1. **Image.** Digest-pinned `amazon/aws-cli` 2.22.35
       `@sha256:6977c83ae3dc99f28fcf8276b9ea5eec33833cd5be40574b34112e98113ec7a2`
       (same as `garage-ensure-buckets` `bucketJob.image`; multi-arch
       index). **k3d (PR B #65):** this digest has **Python 2.7**, **no
       jq**, **no Python 3**, **no openssl**. Parse JSON with `python`
       2.7. Seed the first-boot JWT `secret` with `dd`/`od` (32 hex
       chars). Set `AWS_REQUEST_CHECKSUM_CALCULATION=WHEN_REQUIRED` and
       `AWS_RESPONSE_CHECKSUM_VALIDATION=WHEN_REQUIRED` (Garage
       `copy-object`, rows 25/26).
    2. **How aws-cli reaches Garage.** `verdaccio-s3` keys are
       `AWS_S3_ENDPOINT`, `AWS_DEFAULT_REGION`, `AWS_S3_BUCKET`,
       `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`. aws-cli reads
       `AWS_ENDPOINT_URL`, **not** `AWS_S3_ENDPOINT`. Every `aws`
       invocation passes `--endpoint-url "$AWS_S3_ENDPOINT"`. Path-style:
       there is no env var for it; set `HOME=/tmp`, mount the pod's
       `/tmp` emptyDir (35.9), write
       `[default]\ns3 =\n  addressing_style = path\n` to
       `/tmp/.aws/config` (or `AWS_CONFIG_FILE=/tmp/.aws/config`).
       Default HOME cannot be used: UID 10001 and
       `readOnlyRootFilesystem`. Also `AWS_EC2_METADATA_DISABLED=true`.
       `envFrom` `verdaccio-s3`.
    3. **securityContext** (same as 35.9): UID 10001,
       `allowPrivilegeEscalation: false`, drop ALL capabilities,
       `readOnlyRootFilesystem: true`.
    4. **Resources** (same as the Garage bucket Job): requests `50m` /
       `128Mi`, limit `256Mi`.
    5. **aws-cli status.** Exit **254** for HTTP 404/403/5xx. Exit
       **255** for connection-refused and timeouts. Treat 404 only when
       exit is 254 **and** stderr matches `(404)`. Any other non-zero
       retries within the budget. Pass `--cli-connect-timeout 2` and
       `--cli-read-timeout 5`. One **5-minute** budget for the whole
       init (head-bucket + head-object + copy), retry every 2s. Exhausted
       budget or fail-closed: non-zero exit → Deployment
       **`Init:CrashLoopBackOff`** (kubelet retries the initContainer;
       the main container never starts).
    6. **Steps.**
       1. Loop `head-bucket --bucket "$AWS_S3_BUCKET"` until HTTP 200
          or the budget is gone.
       2. `head-object` key `verdaccio/verdaccio-s3-db.json`.
          **`(404)` in stderr:** `list-objects-v2` on **both** prefixes
          `verdaccio/` and `verdaccio-backup/` (`--max-keys 2` each);
          if **either** prefix has any object, **fail closed** (not
          first boot — otherwise leftover backups look like an empty
          registry). If **both** prefixes are empty, first boot:
          **seed** a valid empty `db.json` (`list:[]`, 32-char `secret`
          from `dd`/`od`, `tokens:[]`) and `put-object` it. Garage
          GetObject 404 is uncaught **`NotFound`** in plugin 12.1.3
          (not `NoSuchKey`); without a seed, Node 24 **exits**
          (`Init` would succeed then main CrashLoop). A fresh empty
          bucket does not deadlock. Wipe-on-invalid-JSON (row 47c)
          still applies; seed only covers missing-key first boot.
          **200:** if `ContentLength` is 0, fail closed. Else
          `copy-object` to
          `verdaccio-backup/verdaccio-s3-db.<unix-ts>.json` (**outside**
          the plugin `keyPrefix` `verdaccio/`, so `backup` npm packages
          and `removePackage`/`deleteKeyPrefix` cannot delete restore
          points), then proceed.
          Each copy is a **point-in-time snapshot from that pod start**.
          A wipe on the restart path (42.9) loses everything published
          or minted since. **No retention in v1:** copies pile up; we
          do not prune to last N.
          **254 without `(404)`, or 255:** retry, then
          `Init:CrashLoopBackOff`. Never treat 5xx or connect errors
          as empty registry.
    7. Rejected for v1: patch/fork the plugin so `init()` rethrows
       non-NoSuchKey (we would own a fork; the unawaited `_createData`
       IIFE remains; we still need the wait). Later: upstream PR.
    8. Rejected: pin an older plugin (not Verdaccio 7 compatible).
    9. **Residual risk (accepted, I-2), not closed by `wait-s3`:**
       main-container restarts (OOMKill at the 512Mi limit, liveness
       failure, or unhandled `_createData` rejection) **skip** init
       containers; TOCTOU between `wait-s3` exit and the plugin
       `GetObject`; a 200 with corrupt JSON still `JSON.parse`-fails
       and resets; a failed init `PutObject` leaves an empty in-memory
       db that the next write (publish / saveToken) overwrites S3 with.

## Consequences

### Positive

1. One mechanism for every app: Verdaccio is a normal `features.yaml`
   entry, visible in the Argo UI with the `gitops-toggle: features.yaml`
   annotation. Chart changes ship by merge, with no `terraform apply`.
2. Per-cluster on/off is now possible **in git** for any app (overlay entry
   `name` + `enabled`), which ADR-023 and ADR-025 lacked. Overlays may also
   layer optional Helm `valueFiles` after the base `valueFile`
   (ApplicationSet `templatePatch`; CI: `scripts/check-features-overlays.sh`).
3. Prod and DR stay as they are: `features.prod.yaml` is `[]` and their
   Terraform root-app object does not change (path stays
   `argocd/bootstrap`). #64 is on `master`; directory-to-kustomize is
   the intended effect of that merge (Negative 17). Prod/DR live
   `sourceType` is the owner's and **not confirmed**.
4. The pod is stateless, and dependency confusion on `@vymarkov/*` is blocked
   by config.

### Negative / risks

1. **The generator change hits every app on every cluster at merge time**
   (Decision 24.2). **#64 is on `master`** (`138cf779`). Mitigated on
   k3d by Decision 31 (rows 12/16/17/18). Rows 10/11 are **due**,
   owner-only, UNVERIFIED. Rows 44–45 are historical, UNVERIFIED.
   This ADR does not claim prod or DR state. This is the main risk
   of this ADR.
2. **Two switches per cluster** for Verdaccio: the git overlay (workload) and
   `verdaccio_enabled` (Terraform Secrets/ConfigMap/Ingress). They can
   disagree. Mitigated by non-optional references (visible failure, no data
   loss) and the `check` block (Decision 27.7).
3. **"`features.yaml` is global" no longer holds.** ADR-002/003/023/025,
   AGENTS.md and `argocd/config/README.md` must say "global unless a
   profile overlay sets `enabled`". `scripts/check-backstage.sh` `enabled()`
   reads only the base; correct while no overlay names a Backstage app, and
   the new script would have to be used if one ever does.
4. **Silent drop of unknown overlay names** by Argo (F8a.1); caught only by
   the CI script.
5. **Flag-off orphans the workload** (`preserveResourcesOnDeletion`,
   Decision 29); full removal is a manual `kubectl delete` on k3d.
6. **k3d root app is no longer `argocd/root-app.yaml` verbatim.** Break-glass
   `kubectl apply -f` on k3d resets it to the prod profile.
7. **Merge = deploy** where the overlay enables the app (`HEAD`).
8. **Shared Garage key.** It can reach every bucket that the bootstrap key
   owns.
9. **No runtime Secret isolation in `platform-apps`** (ADR-019).
10. **OPEN: login PUT behind Tailscale Ingress** may be rate-limited
    (`X-Forwarded-For` without `server.trustProxy`, Decision 38.6).
    `max_users: -1` separately disables registration. CI must not
    assume `npm login` over the tailnet hostname works until 38.6
    is decided.
11. **Two ADR-005 exceptions**, listed in AGENTS.md.
12. **Own image to maintain.**
13. **The uplink cache grows**, with no eviction.
14. **Single replica, Recreate.**
15. **The JWT secret lives in the bucket.**
16. **The plugin is new.**
17. **Directory-to-kustomize source type on prod/DR at PR A merge.**
    #64 is on `master` (`138cf779` / `91e44b1d`). Path stays
    `argocd/bootstrap`; Argo auto-detects kustomize because
    `kustomization.yaml` is on `master` and `root-app.yaml` has no
    explicit type. `argocd app diff` does **not** show comments or
    source type. Prod/DR confirmation of `status.sourceType`: rows
    10/11 are **due**, owner-only, UNVERIFIED; rows 44–45 are
    historical, UNVERIFIED. This ADR does **not** claim prod or DR
    state. **Merge = deploy.**
18. **Plugin `init()` can wipe `verdaccio-s3-db.json`.** A short S3 error
    at Verdaccio start makes 12.1.3 write an empty db and a new JWT
    secret (plugin risk 4). Garage 404 is **`NotFound`** (Node 24
    exits); wait-s3 **seeds** empty `db.json` only when **both**
    prefixes are empty (Decision 42.6). `envFrom` does not cover
    remaining wipe paths. Decision 42 **reduces the start-time
    window**; it does **not** close it (I-2).
    Residual: main-container restarts skip `wait-s3`; TOCTOU after
    `wait-s3` exits; **corrupt JSON at start**; **zero-length or corrupt
    on the restart path** (ContentLength 0 is rejected only at pod
    start); a failed init PutObject leaves an empty in-memory db that
    the next write pushes to S3. `wait-s3` copies `db.json` to
    `verdaccio-backup/verdaccio-s3-db.<ts>.json` (outside `keyPrefix`).
    Each backup is point-in-time from that start; no retention in v1.
    Row 47 documents the window (a/b/c), it does not prove a closed
    fix. If a wipe happens, tarballs may remain but the package list
    and tokens are gone.

## Consequences / follow-ups for the owner

Only items that need your decision. Everything else above is decided. The
earlier three questions are closed: there is no Terraform Application, we
add no per-app finalizer (soft-stop + TF-destroy hang; Decision 29), and
the revision follows the ApplicationSet's `HEAD` (Decision 30).

1. **Ship the generator change as its own PR first?** **Done:** PR A
   `#64` `refactor(argocd): ADR-026 per-profile features overlays`
   merged into `master` at **14:19 WET** on 2026-10-31 as `138cf779`
   (head `91e44b1d`), before this docs PR. PR B
   `feat(verdaccio): ADR-026 private npm registry on S3` from
   `feat/verdaccio-adr-026` still adds the entry, the k3d overlay line,
   the chart, the image and `verdaccio.tf`. Rows 10/11 are **due**,
   owner-only, UNVERIFIED. Rows 44–45 are historical, UNVERIFIED.
2. **DR profile, when you enable prod.** DR uses `features.prod.yaml` too, so
   adding `app-verdaccio` to the prod overlay would also start it on DR,
   where `examples/disaster-recovery` has no Verdaccio Secrets (pod fails visibly), and
   two registries writing one bucket would race (no locking). Recommendation:
   at prod-enable time add a `dr` profile (`features.dr.yaml: []`,
   `argocd/profiles/dr` with `resources: [../../bootstrap]`,
   `argocd_features_profile = "dr"` passed through `examples/disaster-recovery`), applied
   by you on DR. Not now, because it would be a DR diff in this PR.
3. **Guard strength.** Recommendation: the Terraform `check` block
   **warns** (Decision 27.7). An error would block legitimate transitional
   states (prod: Terraform first, overlay second) and a `precondition` would
   need an always-present resource, which breaks zero diff.
4. **Unscoped publish.** Recommendation: **`publish: $nobody`** (and
   `unpublish: $nobody`) on `'**'`, keep `$authenticated` only on
   `@vymarkov/*` (Decision 16). v1 as written (Decision 14) lets any
   htpasswd user publish unscoped names that shadow npmjs. Not changed
   here because Decision 14 was yours.
5. **Worker tooling.** The k3d worker `homelab-sandbox-101` `devbox`
   lacks `go` on PATH (`go` is nix 1.26.7 elsewhere) and lacks
   kustomize **5.7.0** (`kubectl kustomize` is v5.6.0). CI pins 5.7.0
   (Decision 23.2). `argocd --core` needs kube-context namespace
   `argocd`. Not a product decision.
6. **OPEN: Tailscale `X-Forwarded-For` vs `server.trustProxy`.** PR B
   reported express-rate-limit on the login PUT via Ingress;
   in-cluster / port-forward worked. Chart has no `trustProxy`. No
   decision in this ADR (Decision 38.6).

## Rollout (k3d first, prod untouched)

**#64 (PR A) is merged** into `master` at **14:19 WET** on 2026-10-31
as `138cf779` (head `91e44b1d`), **before** this docs PR, against the
earlier agreed order (#63 first). This docs PR (#63) is still open.
Rows 10/11 are **due**, owner-only, UNVERIFIED. Rows 44–45 are
historical and UNVERIFIED (not recorded as done before the merge).
This ADR does not claim prod or DR state.

1. PR A (follow-up 1), branch `refactor/argocd-features-overlays`:
   **shipped in #64** (`138cf779` / `91e44b1d`):
   1. `argocd/bootstrap/applicationset.yaml` generators (Decision 21);
   2. `argocd/bootstrap/kustomization.yaml` and
      `argocd/profiles/k3d/kustomization.yaml` (Decision 23);
   3. `argocd/config/features.prod.yaml` and `features.k3d.yaml`, both `[]`;
   4. `argocd_features_profile` in `terraform/argocd.tf`,
      `examples/complete` sets `"k3d"`;
   5. `scripts/check-features-overlays.sh` + CI wiring;
   6. docs (Negative 3) and the `argocd/root-app.yaml` comment;
      kustomize **5.7.0** in CI (Decision 23.2).
2. PR A k3d gates (relayed, not re-run by reviewer). Row 12: **plan
   only**, `f0387223`. Row 16: **PASS live** on master `138cf779` /
   ADR head `17522a2e` with **no pin** (root path patched to
   `argocd/profiles/k3d` then reverted). Row 17: generate CLI v3.2.6
   as row 17. Row 18: **PASS** live `ErrorOccurred=True` (`f0387223`,
   throwaway) **plus** generate-only exit 20 (`91e44b1d`). owner-only
   rows 44–45: historical, UNVERIFIED.
3. After #64, rows 10–11 are **due** (prod/DR `terraform plan`,
   ApplicationSet conditions, full Application specs, `argocd app
   get root`): owner-only, UNVERIFIED. This ADR does not claim
   prod or DR state.
4. PR B `feat(verdaccio): ADR-026 private npm registry on S3`, branch
   `feat/verdaccio-adr-026`:
   1. this ADR's status to **Accepted** (the ADR itself shipped in PR #63);
   2. `images/verdaccio` + workflow;
   3. `helm/charts/verdaccio` 0.1.0;
   4. `terraform/verdaccio.tf` (Secrets, `verdaccio-public`, Ingress, policy,
      `check` block, outputs, variables);
   5. the `features.yaml` entry and the `features.k3d.yaml` line;
   6. the `homepage_annotations` entry;
   7. `examples/complete` wiring;
   8. AGENTS.md exception lines (ADR-005 exceptions, and the accepted
      `serviceAccount.name` deviation for `sourceKind: directory`).
   9. GHA YAML under `docs/ci/` until a workflow-scoped push copies it
      into `.github/workflows/`.
5. After GHCR publish, re-pin the chart image digest (row 20).
6. PR B gates, on `homelab-sandbox-101` on a throwaway branch of PR B
   (Decision 30.2): rows 13–15, 19–41, 46, **47a/b/c**, **49** (restore
   Job). After first Healthy (row 21): run restore Job **phase 1**
   and copy the printed `secret_sha256_8` for the live db into local
   notes (not Git). That is `EXPECTED_SECRET_SHA8`. The Job hashes
   JSON `.secret` with Python 2.7 **without** a trailing newline;
   use **only** the table value (do not recompute). After merge, k3d
   is re-provisioned from `master`.
7. The owner decides on prod: Hetzner bucket + keys, `verdaccio_enabled = true`
   and apply, the DR profile (follow-up 2), then the prod overlay entry.
   After first prod Healthy: run phase 1 and copy the printed
   `secret_sha256_8` into local notes (same as Rollout 6).

## Rollback

1. **Verdaccio on a cluster:** remove its line from the overlay (merge). The
   ApplicationSet deletes `app-verdaccio` and orphans the workload (Decision
   29). Then
   `kubectl -n platform-apps delete deploy,svc,cm,sa -l app.kubernetes.io/name=verdaccio`
   (k3d by the tester, prod by the owner), then Terraform with
   `verdaccio_enabled = false` removes the Secrets, ConfigMap, Ingress and
   policy.
2. The bucket and its objects stay, including
   `verdaccio-backup/verdaccio-s3-db.<ts>.json` copies from `wait-s3`
   (point-in-time; no retention). **Do not scale the Deployment to 0
   while Argo still manages it.** In `argocd/bootstrap/applicationset.yaml`
   `templatePatch`, `autoSync: "true"` (the `app-verdaccio` entry) sets
   `spec.syncPolicy.automated.prune: true` and `selfHeal: true`.
   `ignoreDifferences` is only
   `/spec/template/metadata/annotations/reloader.stakater.com~1last-reloaded-from`
   on Deployment/StatefulSet/DaemonSet — **not** `replicas`. Self-heal
   puts `replicas: 1` back within seconds. **k3d check (row 48, not
   Verdaccio, relayed, not re-run by reviewer):** with autoSync
   selfHeal true,
   `kubectl scale deploy/homepage -n homepage --replicas=0` on
   `app-homepage` was reverted by Argo in ~13s, app Synced/Healthy.
   The Verdaccio-specific restore race stays a PR B row.

   **Do not pick "newest backup with a non-empty `list`".** A publish
   that triggers the wipe writes `{secret:"<new>", list:[<new pkg>]}`;
   the next start backs that up as the newest non-empty copy, so that
   rule restores the wiped db. Empty wipe is `{secret:"", list:[],
   tokens:[]}` (row 47c: new `secret`).

   **Secret continuity is judged only by the operator from the table.**
   The JWT `secret` lives only inside `db.json` in S3; the Job does
   not guess it from the oldest backup (that restored a wrong/empty
   oldest object in an offline mock). Compare `secret_sha256_8` to
   the **healthy-state 8-hex hash** recorded at first Healthy (row
   21 / Rollout 6 on k3d, Rollout 7 on prod): the
   `secret_sha256_8` **printed by phase 1** for
   `verdaccio/verdaccio-s3-db.json`. The Job hashes JSON `.secret`
   with Python 2.7 **without** a trailing newline. Use that printed
   value as `EXPECTED_SECRET_SHA8` (local notes, not Git). If no
   healthy note exists, use the oldest backup the operator **trusts**
   (not merely the oldest key).

   **Order:**
   1. Pause management: overlay `app-verdaccio` `enabled: "false"` on
      the branch **Argo tracks** (`revision: HEAD` of `master` after
      merge; a PR B throwaway only if root/appset `targetRevision` is
      that throwaway). On k3d, push that branch. On prod, **merge to
      `master`**; Argo deploys within the git **poll interval**. Wait
      until `kubectl -n argocd get application app-verdaccio` is
      **NotFound** **and** `kubectl -n platform-apps get deploy
      verdaccio` still **exists** (orphaned). Then scale:
      `kubectl -n platform-apps scale deploy/verdaccio --replicas=0`.
      Wait until no verdaccio pods remain.
   2. Restore `db.json` with the Job in Rollback 3: **phase 1** prints
      the table only; review it; `kubectl -n platform-apps delete job
      verdaccio-restore-db`; then **phase 2** with `PICK=<key>`
      (must start with `verdaccio-backup/`) and
      `EXPECTED_SECRET_SHA8`. Do not restore while a Verdaccio
      process is running (its next write overwrites S3 with the
      in-memory db).
   3. Flip the overlay back to `"true"` (on prod: merge; deploys
      within the poll interval). The ApplicationSet recreates
      `app-verdaccio`; Argo **adopts** the existing Deployment
      (same name, tracking metadata unchanged). auto-sync sets
      `replicas: 1`. A fresh pod runs `wait-s3`, which backs up the
      restored db. **Verify:** Application Synced/Healthy; Deployment
      exists with `replicas: 1`; `wait-s3` completed (not
      `Init:CrashLoopBackOff`); JWTs that were in the chosen backup
      still work (continuity `secret`); package count matches. Do
      **not** expect `npm adduser` or a new-user `npm login`
      (`max_users: -1`). Tailscale login PUT is **OPEN** (38.6).
3. **`wait-s3` fail-closed (`Init:CrashLoopBackOff`).** `db.json` is
   missing (404) but `verdaccio/` or `verdaccio-backup/` still has
   objects — **not** first boot; do **not** seed. The main container
   **never started**, so Argo selfHeal of `replicas` does not race a
   running Verdaccio; copying the backup while `wait-s3` retries is
   enough (no overlay flip required). First boot (both prefixes empty)
   is Decision 42.6: **seed** empty `db.json`, then the main container
   starts (`enableServiceLinks: false` on the pod).
   **Where `aws` runs:** a one-off Job in `platform-apps`. Garage
   Ingress allows TCP 3900 only from `platform-apps` and `garage`; do
   not run `aws` from a laptop unless you port-forward. Image
   ENTRYPOINT is `aws`. Script is **POSIX `/bin/sh -c`** (no arrays,
   no `pipefail`, no `$'...'`). Same `amazon/aws-cli` 2.22.35 digest
   as Decision 42.1 / `garage-ensure-buckets`. **Confirmed on k3d
   (PR B #65, row 49):** Python **2.7** is present; **no jq**, no
   Python 3, no openssl. JSON/`secret_sha256_8` via `python` 2.7
   `json`+`hashlib`. Never print `.secret`; only the first 8 hex.

   **Two phases (k3d row 49 PASS, PR B #65, relayed).** Phase 1
   (`PHASE=1`, default): print the table and exit 0. Phase 2
   (`PHASE=2`): requires `PICK` starting with `verdaccio-backup/` and
   **`EXPECTED_SECRET_SHA8`**. Fails if either is unset, if `PICK`
   is not under that prefix, if the chosen object's
   `secret_sha256_8` differs, if `list|length` is 0, or if the
   object is INVALID JSON. Before overwrite, `head-object` the
   current db: skip the pre-restore copy **only** on **exit 254
   and** a `(404)`/`(NoSuchKey)` HeadObject error in stderr
   (`when calling the HeadObject operation`). Any other error
   (403, connection exit 255, bucket/endpoint text containing
   `404`) is printed (never secrets) and the Job exits non-zero
   **before any write**. On 200, copy current
   `verdaccio/verdaccio-s3-db.json` to
   `verdaccio-backup/pre-restore-<unix-ts>.json` (outside plugin
   `keyPrefix`). `PICK=verdaccio-backup/pre-restore-<ts>.json` is
   **allowed** (undo a bad restore; it creates another
   `pre-restore-*` copy). Fixed Job name: **`kubectl -n
   platform-apps delete job verdaccio-restore-db`** before applying
   phase 2 (Jobs are immutable). There is **no auto-pick**.

   ```yaml
   apiVersion: batch/v1
   kind: Job
   metadata:
     name: verdaccio-restore-db
     namespace: platform-apps
   spec:
     backoffLimit: 0
     template:
       spec:
         restartPolicy: Never
         securityContext:
           runAsNonRoot: true
           runAsUser: 10001
           fsGroup: 10001
         containers:
           - name: restore
             image: amazon/aws-cli:2.22.35@sha256:6977c83ae3dc99f28fcf8276b9ea5eec33833cd5be40574b34112e98113ec7a2
             command: ["/bin/sh", "-c"]
             args:
               - |
                 set -eu
                 mkdir -p /tmp/.aws /tmp/restore
                 printf '[default]\ns3 =\n  addressing_style = path\n' > /tmp/.aws/config
                 TAB=$(printf '\t')
                 rows=/tmp/restore/rows.tsv
                 : > "$rows"
                 # aws-cli 2.22.35 has Python 2.7 and no jq (ADR pin).
                 json_meta() {
                   f=$1
                   printf '%s\n' \
                     'import json, hashlib, sys' \
                     'try:' \
                     '    d = json.load(open(sys.argv[1]))' \
                     'except Exception:' \
                     '    sys.stdout.write("INVALID\tINVALID\n")' \
                     '    sys.exit(0)' \
                     'if not isinstance(d, dict) or not isinstance(d.get("list"), list):' \
                     '    sys.stdout.write("INVALID\tINVALID\n")' \
                     '    sys.exit(0)' \
                     's = d.get("secret")' \
                     'if not isinstance(s, basestring):' \
                     '    sys.stdout.write("INVALID\tINVALID\n")' \
                     '    sys.exit(0)' \
                     'if isinstance(s, unicode):' \
                     '    s = s.encode("utf-8")' \
                     'h = hashlib.sha256(s).hexdigest()[:8]' \
                     'sys.stdout.write("%d\t%s\n" % (len(d["list"]), h))' \
                   | python - "$f"
                 }
                 aws_s3() {
                   aws s3api "$@" --endpoint-url "$AWS_S3_ENDPOINT" --cli-connect-timeout 2 --cli-read-timeout 5
                 }
                 row() {
                   key=$1
                   if ! aws_s3 head-object --bucket "$AWS_S3_BUCKET" --key "$key" \
                     --query LastModified --output text >/tmp/restore/lm.txt 2>/tmp/restore/head.err; then
                     printf '%s\tMISSING\t\t\n' "$key" | tee -a "$rows"
                     return 0
                   fi
                   lm=$(cat /tmp/restore/lm.txt)
                   aws_s3 get-object --bucket "$AWS_S3_BUCKET" --key "$key" /tmp/restore/obj.json >/dev/null
                   meta=$(json_meta /tmp/restore/obj.json)
                   llen=$(printf '%s\n' "$meta" | cut -f1)
                   sh8=$(printf '%s\n' "$meta" | cut -f2)
                   printf '%s\t%s\t%s\t%s\n' "$key" "$lm" "$llen" "$sh8" | tee -a "$rows"
                 }
                 echo 'key'"$TAB"'LastModified'"$TAB"'list_len'"$TAB"'secret_sha256_8'
                 row verdaccio/verdaccio-s3-db.json
                 set +e
                 keys=$(aws_s3 list-objects-v2 --bucket "$AWS_S3_BUCKET" --prefix verdaccio-backup/ \
                   --query 'Contents[].Key' --output text 2>/tmp/restore/list.err)
                 list_rc=$?
                 set -e
                 if [ "$list_rc" -ne 0 ]; then
                   echo "list-objects-v2 verdaccio-backup/ failed" >&2
                   cat /tmp/restore/list.err >&2
                   exit 1
                 fi
                 if [ -z "$keys" ] || [ "$keys" = "None" ]; then
                   echo "no backups under verdaccio-backup/" >&2
                 else
                   echo "$keys" | tr '\t' '\n' | while read -r k; do
                     [ -n "$k" ] && row "$k"
                   done
                 fi
                 echo "phase 1: table only. Review, then PHASE=2 PICK=<key> EXPECTED_SECRET_SHA8=<sha8>"
                 PHASE=${PHASE:-1}
                 if [ "$PHASE" != 2 ]; then
                   exit 0
                 fi
                 if [ -z "${EXPECTED_SECRET_SHA8:-}" ]; then
                   echo "EXPECTED_SECRET_SHA8 is required for phase 2" >&2
                   exit 1
                 fi
                 if [ -z "${PICK:-}" ]; then
                   echo "PICK is required for phase 2" >&2
                   exit 1
                 fi
                 case "$PICK" in
                   verdaccio-backup/*) ;;
                   *)
                     echo "PICK must start with verdaccio-backup/: $PICK" >&2
                     exit 1
                     ;;
                 esac
                 rec=$(awk -F'\t' -v p="$PICK" '$1==p { print; exit }' "$rows")
                 if [ -z "$rec" ]; then
                   echo "PICK not in table: $PICK" >&2
                   exit 1
                 fi
                 llen=$(printf '%s\n' "$rec" | cut -f3)
                 sh8=$(printf '%s\n' "$rec" | cut -f4)
                 if [ "$llen" = "INVALID" ] || [ "$llen" = "MISSING" ] || [ -z "$llen" ]; then
                   echo "PICK is not restorable ($llen)" >&2
                   exit 1
                 fi
                 if [ "$llen" = "0" ]; then
                   echo "refusing backup with 0 packages: $PICK" >&2
                   exit 1
                 fi
                 if [ "$sh8" != "$EXPECTED_SECRET_SHA8" ]; then
                   echo "secret sha8 $sh8 != EXPECTED_SECRET_SHA8 $EXPECTED_SECRET_SHA8" >&2
                   exit 1
                 fi
                 ts=$(date +%s)
                 set +e
                 aws_s3 head-object --bucket "$AWS_S3_BUCKET" --key verdaccio/verdaccio-s3-db.json \
                   >/tmp/restore/live-head.json 2>/tmp/restore/live-head.err
                 live_rc=$?
                 set -e
                 if [ "$live_rc" -eq 0 ]; then
                   aws_s3 copy-object --copy-source "$AWS_S3_BUCKET/verdaccio/verdaccio-s3-db.json" \
                     --bucket "$AWS_S3_BUCKET" --key "verdaccio-backup/pre-restore-${ts}.json"
                   echo "saved current db to verdaccio-backup/pre-restore-${ts}.json"
                 elif [ "$live_rc" -eq 254 ] && grep -Eq '\((404|NoSuchKey)\) when calling the HeadObject operation' /tmp/restore/live-head.err; then
                   echo "no current verdaccio/verdaccio-s3-db.json (404); skip pre-restore copy"
                 else
                   echo "head-object current db failed (not 404); not overwriting" >&2
                   cat /tmp/restore/live-head.err >&2
                   exit 1
                 fi
                 aws_s3 copy-object --copy-source "$AWS_S3_BUCKET/$PICK" \
                   --bucket "$AWS_S3_BUCKET" --key verdaccio/verdaccio-s3-db.json
             env:
               - name: HOME
                 value: /tmp
               - name: AWS_EC2_METADATA_DISABLED
                 value: "true"
               - name: AWS_REQUEST_CHECKSUM_CALCULATION
                 value: WHEN_REQUIRED
               - name: AWS_RESPONSE_CHECKSUM_VALIDATION
                 value: WHEN_REQUIRED
               - name: PHASE
                 value: "1"
               - name: PICK
                 value: ""
               - name: EXPECTED_SECRET_SHA8
                 value: ""
             envFrom:
               - secretRef:
                   name: verdaccio-s3
             securityContext:
               allowPrivilegeEscalation: false
               capabilities: { drop: ["ALL"] }
               readOnlyRootFilesystem: true
               runAsNonRoot: true
               runAsUser: 10001
             resources:
               requests: { cpu: 50m, memory: 128Mi }
               limits: { memory: 256Mi }
             volumeMounts:
               - name: tmp
                 mountPath: /tmp
         volumes:
           - name: tmp
             emptyDir: {}
   ```

   Table columns: `key`, `LastModified`, `list|length`, `secret_sha256_8`
   (never the secret). INVALID JSON is printed as `INVALID` and cannot
   be `PICK`. `PICK` must start with `verdaccio-backup/`. Empty
   `verdaccio-backup/` after a **successful** list prints `no backups
   under verdaccio-backup/`; a failed list prints `list.err` and
   exits non-zero. Phase 2 `copy-object` of `PICK` onto
   `verdaccio/verdaccio-s3-db.json` only after the pre-restore copy
   (or a confirmed exit-254 `(404)`/`(NoSuchKey)` HeadObject
   error). `PICK` of a `pre-restore-*` object is allowed.
   JSON/`secret_sha256_8` via Python 2.7 (no jq). Record
   `EXPECTED_SECRET_SHA8` from the **phase 1 printed** column (hash
   without newline). **k3d row 49 PASS** (PR B #65, relayed).

   **Delete both prefixes** is destructive, **owner only**:
   `list-objects-v2` for `verdaccio/` and `verdaccio-backup/` first,
   then delete only if the intent is a reset. A **fresh empty bucket**
   (both prefixes empty) is first boot: wait-s3 **seeds** empty
   `db.json` (Decision 42.6) and does not deadlock.
4. **Pause without removal:** the overlay flip alone is the pause (the pod
   keeps running unmanaged). Turning off auto-sync in the Argo UI does not
   stick: the ApplicationSet controller rewrites the Application spec.
5. **Generator change:** revert PR A. The root app restores the single-file
   generator; because the generated Applications are identical, nothing is
   recreated. On k3d, run Terraform (**root path back to
   `argocd/bootstrap`**) **before or together with** the revert. If the
   revert lands first, the k3d root app still points at
   `argocd/profiles/k3d`, which the revert deletes.

## Verification

Evidence per row: commit SHA, machine (`homelab-sandbox-101`), cluster
(`homelab-sandbox`), exact commands, and output with secrets redacted.
Terraform runs on k3d only. `env` must match `just provision` (`ENV`,
else `$HOSTNAME`; on this worker `homelab-sandbox-101`):
`eval "$(just k3d-env)"`
`TF_CLI_ARGS='-var=env=homelab-sandbox-101' terraform -chdir=examples/complete plan`
`TF_CLI_ARGS='-var=env=homelab-sandbox-101' terraform -chdir=examples/complete apply`
(or `just provision homelab-sandbox-101`, which overwrites
`TF_CLI_ARGS` to `-var=env=<env>` only). `argocd --core` needs
kube-context namespace `argocd`. Rows marked "owner only" are
never run by an agent.

| # | Check | Expected | Status |
|---|-------|----------|--------|
| 1 | Verdaccio 7.0.2 is npm `latest`, MIT, Node >= 24 | as stated | Verified 2026-10-31 (npm registry metadata) |
| 2 | `verdaccio/verdaccio:7.0.2` index digest | `sha256:5623458a…892c`, amd64+arm64 | Verified 2026-10-31 (Docker Hub API) |
| 3 | `verdaccio-aws-s3-storage` 12.1.3, Verdaccio >= 7, `s3ForcePathStyle`, `dynamoTableName: none`, env substitution | as stated | Verified 2026-10-31 (README + 12.1.3 tarball) |
| 4a | Plugin sets no checksum mode; uploads send `ACL`; `init()` swallows any `_getData` error then `_putData` of empty db | as stated (plugin risk 4) | Verified 2026-10-31 (12.1.3 `lib/index.js` source read) |
| 4b | Runtime wipe of `verdaccio-s3-db.json` / tokens on S3 error at start | see row 47 | k3d: first-boot 404 **seeded** (not wipe); invalid JSON **does** wipe (47c PASS). 47a PASS; 47b INCONCLUSIVE. **Relayed, not re-run by reviewer** (PR B #65 `cbad76d6`) |
| 5 | Repo facts in F8: one git files generator on `features.yaml` at `HEAD` with the `enabled` selector on the child; `preserveResourcesOnDeletion: true`; no template finalizer; Reloader `ignoreDifferences` for every app; root app = plain directory `argocd/bootstrap`, applied by TF `kubernetes_manifest` from the file; `argocd/bootstrap` has only `applicationset.yaml`; `var.env` free-form; `check-helm-charts` path-based; argo-cd chart 9.3.7 = Argo CD v3.2.6 | as stated | Verified 2026-10-31 (read `master` and the argo-helm `Chart.yaml`) |
| 6 | Argo v3.2.6 semantics in F8a (merge override/drop, duplicate error, zero-param child OK, top-level selector after merge, `path` params) | as stated | Verified 2026-10-31 by reading tag `v3.2.6` (chart 9.3.7) source only; not run. PR #63 review: `merge.go` / `generator_spec_processor.go` / `git.go` identical to `release-3.2` |
| 7 | `check-features-overlays.sh --against origin/master` at ADR head `17522a2e` (also `check-backstage.sh`). Worker: `kubectl kustomize` v5.6.0; kustomize 5.7.0 and `go` not on PATH (follow-up 5). PR B: same scripts on #65 | pass (prod extras empty; k3d extra only `app-verdaccio`) | PASS (PR A, relayed). PR B: **PASS** (`check-verdaccio.sh` + overlays); **relayed, not re-run by reviewer** |
| 8 | `kustomize build argocd/bootstrap` vs `master` `applicationset.yaml`; `kustomize build argocd/profiles/k3d` | equal except `.spec.generators` **and comments**; k3d build differs only in the overlay path; nested `bootstrap/profiles` must **fail** | UNVERIFIED |
| 9 | Go renderer (`check-homepage-appset.sh` **templatePatch only**), every enabled item, before vs after (prod profile) | empty diff of params; not a full Application render | UNVERIFIED |
| 10 | Prod after #64 (`138cf779` / `91e44b1d`, 14:19 WET 2026-10-31): **due** — `terraform -chdir=terraform plan`; ApplicationSet conditions; **full** Application specs sorted by name (incl. `metadata.generation`); `argocd app get root` `status.sourceType` | no TF changes; no `ErrorOccurred`; specs unchanged; sourceType=Kustomize | UNVERIFIED (owner only, **due**). This ADR does not claim prod state. |
| 11 | DR after #64 (`138cf779` / `91e44b1d`, 14:19 WET 2026-10-31): **due** — `examples/disaster-recovery` plan; same Argo checks as row 10 (full specs sorted by name) | no changes | UNVERIFIED (owner only, **due**). This ADR does not claim DR state. |
| 12 | k3d **plan only** at #64 `f0387223` (not re-run post-merge): module argument `argocd_features_profile = "k3d"` in `examples/complete/main.tf` (not `TF_VAR`); `env` must match `just provision` (`ENV`, else `$HOSTNAME`); `eval "$(just k3d-env)"` then `TF_CLI_ARGS='-var=env=homelab-sandbox-101' terraform -chdir=examples/complete plan` (`just provision` overwrites `TF_CLI_ARGS` to `-var=env=<env>` only) | only `kubernetes_manifest.argocd_root` `spec.source.path` → `argocd/profiles/k3d` | PASS (PR A only), relayed, plan only at `f0387223` |
| 13 | k3d stage 1 greenfield (`argocd_root_app_enabled=false`, `verdaccio_enabled=true`) | plans without Application CRD; Secrets + ConfigMap planned | **PASS** (PR B #65): `Plan: 0 to add, 0 to change, 1 to destroy` (root Application only). **Relayed, not re-run by reviewer** |
| 14 | Precondition: `verdaccio_enabled=true`, `argocd_enabled=false` | plan error | **PASS** (PR B #65): `verdaccio_enabled requires argocd_enabled`. **Relayed, not re-run by reviewer** |
| 15 | `check` block: k3d overlay on, `verdaccio_enabled=false` | warning, plan succeeds | **PASS** (PR B #65): check warning; `Plan: 0 to add, 1 to change, 4 to destroy`. **Relayed, not re-run by reviewer** |
| 16 | k3d Applications snapshot before/after the profile switch (**full specs**, sorted by name). **Post-merge LIVE** (2026-10-31, ADR head `17522a2e`, master `138cf779`, **no pin**): patch Terraform-owned root path to `argocd/profiles/k3d` (overlay `features.k3d.yaml`), then revert to `argocd/bootstrap`. Why patch/revert instead of Terraform: `examples/complete` sets `argocd_features_profile = "k3d"` at **apply** time, but this sandbox root had been left on `argocd/bootstrap` by the earlier throwaway/generate tests (row 12 was **plan-only** at `f0387223`, no Terraform apply of `argocd_features_profile = "k3d"`); the next `just provision` would move it to `argocd/profiles/k3d`. homelab-sandbox-101, context `k3d-homelab-sandbox`. **PR B:** pin generator `revision`s **and** template `targetRevision` so Verdaccio deploys from the throwaway SHA | `ErrorOccurred=False`; 18 names identical (17 apps + root); full generated-app specs identical; only root path changed; after revert Synced/Healthy | PASS (PR A, live on master, relayed, not re-run by reviewer). PR B: UNVERIFIED |
| 17 | `argocd appset generate --core` (kube-context namespace **must** be `argocd`) of `/tmp/adr026/appset-prod.yaml` from `argocd/bootstrap/applicationset.yaml` (CLI v3.2.6+65b0293, binary sha256 `ebe1676c…09349` matches `cli_checksums.txt`, server v3.2.6). Construction: `mkdir -p /tmp/adr026`; `git show 91e44b1d:argocd/bootstrap/applicationset.yaml > /tmp/adr026/appset-prod.yaml` (or `kustomize build argocd/bootstrap`); pin both merge git generator `revision`s with `yq`, keep template `targetRevision: HEAD`. Post-merge generate on live merge generator (ADR head `17522a2e` / master `138cf779`): empty overlay; non-empty list overlay `{name: app-homepage, enabled: "true"}`; unknown name; duplicate name. homelab-sandbox-101, context `k3d-homelab-sandbox` | empty overlay: 17 = live; `{name: app-homepage, enabled: "true"}`: 17 names, specs identical; unknown name dropped exit 0; duplicate exit 20. Earlier pin-to-`91e44b1d` run: 17 apps, full spec and annotations equal live (0 mismatches) | PASS (PR A), CLI v3.2.6 `--core`; **relayed, not re-run by reviewer** |
| 18 | Duplicate overlay `name` `app-homepage`. (1) Live controller on throwaway `f0387223` (relayed). (2) `appset generate` only at `91e44b1d` (never applied) | (1) `ErrorOccurred=True \| error getting param sets by merge key: the parameters from a generator were not unique by the given mergeKeys, Merge requires all param sets to be unique. Duplicate key was {"name":"app-homepage"}` (`ParametersGenerated=False`, `ResourcesUpToDate=False`, same message). (2) exit 20, same Duplicate key | PASS live `ErrorOccurred=True` (`f0387223`, relayed, throwaway) plus generate-only exit 20 at `91e44b1d` (relayed) |
| 19 | Offline `helm template verdaccio helm/charts/verdaccio` | only `verdaccio`/`verdaccio-*` objects including `ServiceAccount` `verdaccio` and initContainer `wait-s3`; no Ingress/NP/RBAC/CRD/hooks; Reloader annotations; `enableServiceLinks: false` | **PASS** (PR B #65): helm lint 0 failed; kinds ConfigMap, Deployment, Service, ServiceAccount. **Relayed, not re-run by reviewer** |
| 20 | Image builds amd64/arm64, plugin present, `verdaccio --version` = 7.0.2; GHCR publish | OK; chart digest is GHCR index | **FAIL (partial)** (PR B #65): local amd64 `v7.0.2`, plugin dir present, digest `sha256:e53b42fd…fa93` in chart. GHCR publish denied (`packages: write` / workflow scope). No arm64 index. Re-pin after CI publishes. **Relayed, not re-run by reviewer** |
| 21 | k3d: `argocd app get app-verdaccio` | Synced + Healthy at the throwaway branch SHA; annotation `gitops-toggle: features.yaml`; Reloader `ignoreDifferences` present | **PASS** (PR B #65, throwaway `9ec1db0`/`abb08f8`). **Relayed, not re-run by reviewer** |
| 22 | `GET /-/ping` 200 via the Tailscale host | OK | **PASS** (PR B #65): `http=200` body `{}`. **Relayed, not re-run by reviewer** |
| 23 | Pod: SA `verdaccio`, no token mounted, non-root, read-only root FS | OK | **PASS** (PR B #65): `automount=false`, `runAsUser=10001`, no SA token file. **Relayed, not re-run by reviewer** |
| 24 | `npm publish` of `@vymarkov/adr026-smoke` to Garage | object under `verdaccio/` in bucket `verdaccio` | **PASS** (PR B #65): tgz + package.json keys; Garage PutObject logs. **Relayed, not re-run by reviewer** |
| 25 | Garage accepts plugin PUTs with `WHEN_REQUIRED`; without it (diagnostic) | with: OK; without: record | **PASS (with)** / **NOT RUN (without)** (PR B #65; without would risk the live registry). **Relayed, not re-run by reviewer** |
| 26 | k3d: Garage accepts plugin `PutObject`/`CreateMultipartUpload` with `x-amz-acl: private` (S3 page/ACL endpoints 501 only; header on PutObject **not** documented) | no 501; object stored | **PASS** (PR B #65): `grep -c ' 501 '` on `garage-0` = `0`; plugin sent `x-amz-acl: private`; Garage accepted. **Relayed, not re-run by reviewer** |
| 27 | Public package proxied and cached in S3 | OK | **PASS** (PR B #65): `npm view lodash version` `4.18.1`; S3 tgz+package.json. **Relayed, not re-run by reviewer** |
| 28 | `@vymarkov/*` not proxied | 404, no uplink request | **PASS** (PR B #65): `E404`; after 0.1.5 no `registry.npmjs` in pod logs. **Relayed, not re-run by reviewer** |
| 29 | Anonymous `npm view` / publish | 401/403 | **PASS** (PR B #65): anon GET/PUT `http=401`. **Relayed, not re-run by reviewer** |
| 30 | Pod delete → smoke package and old token still work | OK | **PASS** (PR B #65): new pod UID; smoke `1.0.0`; db ETag unchanged. **Relayed, not re-run by reviewer** |
| 31 | **Secret-change restart:** change a key in `verdaccio-s3` | Reloader rolls the Deployment **and** `app-verdaccio` stays Synced | **PASS** (PR B #65): `kubectl patch` of Secret data (full `examples/complete` apply SSA-conflicts on `argocd/root`). Reloader new pod, `last-reloaded-from` SECRET `verdaccio-s3`. **Relayed, not re-run by reviewer** |
| 32 | Change `verdaccio-htpasswd` (add a bcrypt line via Terraform, not `npm adduser`) | Reloader rolls the pod. **`max_users: -1` is intended:** no HTTP registration (`PUT /-/user` → `409`); users only via htpasswd Secret. Tailscale login PUT **OPEN** (38.6) | **PASS (Reloader)** / **FAIL (new-user PUT 409, intended)** (PR B #65). Existing JWT still fetched packages. **Relayed, not re-run by reviewer** |
| 33 | Change `verdaccio-public` | pod restarts; tarball URLs in metadata use the new URL | **PASS** (PR B #65): patched URL; Reloader; `npm view` tarball host matched; reverted. **Relayed, not re-run by reviewer** |
| 34 | Push a chart change (bumped `Chart.yaml`) to the throwaway branch | Argo syncs it without `terraform apply` | **PASS** (PR B #65): chart 0.1.5, `helm.sh/chart=verdaccio-0.1.5`, Synced/Healthy. **Relayed, not re-run by reviewer** |
| 35 | Overlay `app-verdaccio` off on k3d | Application deleted, workload orphaned; `kubectl delete -l app.kubernetes.io/name=verdaccio` removes it; TF flag-off apply does not hang | **PASS** (PR B #65): Application deleted; deploy remained; kubectl delete; TF flag-off destroyed Secrets (apply exit 1 from known SSA on `argocd/root`, did not hang). **Relayed, not re-run by reviewer** |
| 36 | Overlay on, Secrets absent (`verdaccio_enabled=false`) | pod **`FailedMount`** (htpasswd volume; not `CreateContainerConfigError`), app not Healthy; TF apply with flag on recovers | **PASS** (PR B #65): `FailedMount secret "verdaccio-htpasswd" not found`; targeted TF `Resources: 4 added`; then Synced/Healthy, ping 200, smoke `1.0.0`. **Relayed, not re-run by reviewer** |
| 37 | `network_policies_enabled=true`: tailscale → 4873 and platform-apps → garage:3900 | plan includes NP | **PASS (plan)** (PR B #65): `verdaccio-allow-ingress` + `allow-s3-from-platform-apps`, `Plan: 7 to add`. Live NP **not applied** (`network_policies_enabled` default false). **Relayed, not re-run by reviewer** |
| 38 | Deny path | Not claimed (ADR-025 row 18) | **NOT RUN** (PR B #65). Deny not claimed. |
| 39 | Precondition: Garage on, bucket not in plural `object_storage_buckets` (singular bootstrap bucket does not count) | plan error | **PASS** (PR B #65): `verdaccio_bucket must be in object_storage_buckets`. **Relayed, not re-run by reviewer** |
| 40 | Precondition: Garage off and Hetzner vars missing | plan error | **PASS** (PR B #65): same precondition, empty `verdaccio_s3_*`. **Relayed, not re-run by reviewer** |
| 41 | CI scripts + `ci` user: bcrypt line in Terraform `verdaccio-htpasswd` (not `npm adduser`). Workflows in `docs/ci/`. `npm login` over Tailscale hostname **OPEN** (38.6) | scripts OK; no self-registration | **PASS** (PR B #65) for the scripts. Login-via-Ingress **OPEN**. **Relayed, not re-run by reviewer** |
| 42 | Hetzner Object Storage with the plugin | OK | UNVERIFIED (prod, owner only) |
| 43 | `verdaccio-openid` 0.19.0 with 7.0.2 and Pocket ID | — | UNVERIFIED (deferred) |
| 44 | Historical pre-merge procedure for PR A (now post-merge; #64 `138cf779` / `91e44b1d` at 14:19 WET 2026-10-31): `argocd app diff root --revision` / `manifests --revision`; after merge `argocd app get root`. **Not recorded as done before the merge.** | generator body only in `diff`; sourceType via manifests/`get`; path still `argocd/bootstrap` | UNVERIFIED (owner only, historical). This ADR does not claim prod/DR state. |
| 45 | Historical pre-merge procedure for PR A (now post-merge; #64 `138cf779` / `91e44b1d` at 14:19 WET 2026-10-31): `argocd appset generate` of the prod ApplicationSet vs live Applications on prod (and DR). **Not recorded as done before the merge.** | full specs equal, sorted by name | UNVERIFIED (owner only, historical). This ADR does not claim prod/DR state. |
| 46 | k3d: `garage-ensure-buckets` Job succeeded (`head-bucket verdaccio`) **before** `app-verdaccio` is Healthy | bucket exists first; wait-s3 may **seed** empty `db.json` on first boot | **PASS** (PR B #65): wait-s3 log `first boot (both prefixes empty); seeding empty db.json` after head-bucket. **Relayed, not re-run by reviewer** |
| 47 | k3d wipe window (`homelab-sandbox-101`). Induce the outage by **scaling `garage` to 0** (do **not** use a NetworkPolicy: ADR-025 row 18). Before: publish `@vymarkov/*` smoke, mint a token, record `db.json` ETag/sha256 and package count. **(a)** Garage scaled to 0 at **pod start**: `Init:CrashLoopBackOff` or init waiting; main never started (`restartCount` of the verdaccio container stays 0); after scale-up **same ETag and token**. **(b)** Garage at 0, `kubectl exec -n platform-apps -c verdaccio <pod> -- kill 1`. If `restartCount` does not increase, Node as PID 1 ignored SIGTERM: fallback `crictl stop <ctr>` of the **main** container only on the k3d node (must not re-run init). Confirm initContainer did not re-run. Scale Garage up **without** deleting the pod. **Recheck `restartCount` immediately before the post-recovery write** — if it increased after Garage came back (`_createData` unhandled rejection / Node 24 exit), the in-memory empty db is gone and the run is **inconclusive**. Else publish `@vymarkov/wipe-probe-<ts>` (new name) or `npm token create`; compare ETag, package count, smoke token. **(c)** Scratch control, **not** prefixes `verdaccio/` or `verdaccio-backup/`: a **separate** Deployment (or Job) in `platform-apps` using the Verdaccio image, **no** `wait-s3`. `keyPrefix` is in the Verdaccio **config**, not the Secret: give the scratch workload its **own ConfigMap** (`config.yaml` with `keyPrefix: verdaccio-scratch47c/`). `envFrom` `verdaccio-s3` only for AWS keys (do not put the prefix there). Keep a copy of the object, `put-object` **invalid JSON** as `verdaccio-scratch47c/verdaccio-s3-db.json`, start that Deployment. Expected: `db.json` becomes **valid JSON** with an **empty `list`** and a **new `secret`**. Cleanup: delete the scratch Deployment/Job/ConfigMap and `delete-objects` under `verdaccio-scratch47c/` | (a) ETag/token unchanged; (b) INCONCLUSIVE if restartCount rose after Garage up; (c) wipe on invalid JSON | **(a) PASS** (Init waiting, smoke/ETag unchanged). **(b) INCONCLUSIVE** (ADR rule: restartCount 0→1 then 2 after garage up; **db ETag unchanged**, smoke still `1.0.0`; no wipe observed). **(c) PASS** (scratch invalid JSON → valid empty list, new secret hash; prod prefix untouched). PR B #65, homelab-sandbox-101. **Relayed, not re-run by reviewer** |
| 48 | k3d selfHeal (Rollback 2): `kubectl scale deploy/homepage -n homepage --replicas=0` while `app-homepage` has autoSync selfHeal true | Argo reverts replicas; app Synced/Healthy | **PASS** PR A (~13s) and **PASS** PR B #65 (**4s**). homelab-sandbox-101. **Relayed, not re-run by reviewer** |
| 49 | k3d restore Job (Rollback 3) against Garage on worker **homelab-sandbox-101**. POSIX `/bin/sh -c`, Python 2.7 (no jq). Two-phase `PICK`/`EXPECTED_SECRET_SHA8`. Skip pre-restore copy only on exit **254** and `(404)`/`(NoSuchKey)` HeadObject text. `PICK=pre-restore-*` allowed | phase 1 table + sha8; wrong sha8 / bad prefix / INVALID / 0-package refused; list fail / `npm-404` / `:4040` non-zero **at list-objects** (not live HeadObject), no overwrite; good PICK restored | **PASS** (PR B #65). **Relayed, not re-run by reviewer** |
