# ADR-040: Consumer overlay values for Argo CD helm apps

- Status: Proposed
- Date: 2026-12-01
- Deciders: owner
- Related:
  - [ADR-002](ADR-002-argocd-gitops-minimal-terraform.md) / [ADR-003](ADR-003-two-command-platform-bootstrap.md) (Argo CD owns day-2 apps; `root` is the only Terraform-owned Application)
  - [ADR-013](ADR-013-homepage-dashboard.md) (Homepage tiles from Ingress annotations)
  - [ADR-034](ADR-034-public-homelab-repo.md) (public repo, private deployments consume it)
  - [ADR-035](ADR-035-argo-cluster-parameters.md) (cluster parameters in generator values)
  - [ADR-038](ADR-038-t3-relay-k3d.md), [ADR-039](ADR-039-t3-relay-main-module.md) (T3 relay; ADR-038 decided "No Homepage tile")
  - `argocd/bootstrap/applicationset.yaml`, `terraform/argocd.tf`

## Context

A deployment repo (the private `homelab-infra`) consumes this repo as a pinned
Terraform module (`ref=vX.Y.Z`). Argo CD reads the code repo at the same pin
(`argocd_github_repo_url`, `argocd_code_revision`), so the consumer cannot add
or change anything in `argocd/` without a change here and a release.

The consumer's first concrete need: a Homepage tile for `app-t3-relay`. The
tile is only Ingress annotations in the chart values, but the values live in
`argocd/apps/t3-relay/values.yaml` in this repo. The general need is wider: any
consumer-specific value (annotations, resources, extra env, node selectors)
for any module app, without forking and without a module release per tweak.

What the module gives a consumer today (`terraform/variables.tf`):

- `argocd_app_enable_overrides`: turns an app on by name, nothing else.
- `argocd_app_source_overrides`: replaces the source of a **directory** app
  only. The helm branch of `templatePatch` reads `.values.codeRepoUrl` and
  ignores `sourceRepoUrl`, so it does not apply to helm apps.
- `argocd_features_profile`: a closed list (`prod`, `k3d`,
  `disaster-recovery-test`).

The ApplicationSet `homelab` and its generator patches are built inside the
module and applied through the `root` Application's kustomize patches. There is
no extension point for helm values.

### What was checked in the Argo CD documentation (2026-12-01)

Pages under `argo-cd.readthedocs.io/en/stable/`. None of the fetched text states
a version, so match against the pinned Argo CD (3.1.9) before implementing.

- **Multiple sources:** a source with `ref` only supplies value files
  (`$ref/path/values.yaml`); it cannot be a Helm chart. `$ref` works only at the
  start of a value-file path. Value files apply in list order. A `ref` source
  without `path` generates no resources, so there is no
  `RepeatedResourceWarning` from it.
- **Server-Side Apply with a partial manifest** is supported ("patch existing
  resources … not fully managed by Argo CD"), with `Validate=false` and always
  `--force-conflicts`. The docs do not say what happens to `tracking-id` when a
  second Application applies a partial manifest onto a resource owned by
  another one.
- **`ignoreApplicationDifferences`** (ApplicationSet) and
  **`ignoreDifferences` with `managedFieldsManagers`** exist, but both are
  configured on objects this repo's templates own.
- Not found in the docs: `helm.ignoreMissingValueFiles` was **not** among the
  fetched pages. It is a known Application field, but it must be confirmed for
  3.1 before this ADR is accepted (see Test plan).

## Options

1. **Overlay values repo via a `ref` source (chosen).** The ApplicationSet
   adds one more `ref` source (consumer repo) and one more `valueFile` per
   helm app. The consumer writes `<overlayPath>/<app name>.yaml`. Official
   mechanism for "values from another repo"; no new object kinds.
2. **Arbitrary element overrides** (`argocd_app_element_overrides`, a map of
   app name to extra `features.yaml` keys, merged by name like
   `argocd_app_enable_overrides`). Lets the consumer set a `homepage:` block
   and any other element key. Narrow: it only reaches what `templatePatch`
   already reads, so every new tweak needs a template change and a release.
3. **Fork the repo.** Rejected: ADR-034 makes this repo reusable as-is.
4. **Terraform `kubernetes_annotations` on the live Ingress** from the
   consumer. Argo's SSA would likely leave the extra annotations alone, but
   it puts an Argo-owned object under Terraform, contradicts ADR-003 for
   day-2 apps, and fails on a cluster where the Ingress does not exist yet.
5. **A second Application (partial manifest, SSA) from the consumer repo.**
   Works without a module change in principle, but needs the consumer's own
   `Application` bootstrapped outside the root, and shared-resource ownership
   is undocumented (see above). Not a general values mechanism.
6. **The consumer owns its own `root` Application** and copies this module's
   kustomize patches. Rejected: duplicates internal logic (base domain, ts
   suffix, enable overrides) that breaks silently on a module bump.

## Decision

1. **Overlay values repo.** Three new module variables, all optional:

   | Variable | Default | Meaning |
   | --- | --- | --- |
   | `argocd_overlay_repo_url` | `""` | Consumer repo with value files. Empty = feature off, rendered Applications unchanged. |
   | `argocd_overlay_revision` | `"HEAD"` | Revision of that repo (consumer pins it independently of `argocd_code_revision`). |
   | `argocd_overlay_path` | `"overlay"` | Directory in that repo. |

2. **File convention.** For every **helm** app generated by `homelab`, the file
   is `<argocd_overlay_path>/<Application name>.yaml` (for example
   `overlay/app-t3-relay.yaml`). A missing file is not an error.

3. **ApplicationSet.** `argocd/bootstrap/applicationset.yaml`:
   - generator `values` gain `overlayRepoUrl`, `overlayRevision`,
     `overlayPath`, empty by default so `missingkey=error` still renders;
   - when `overlayRepoUrl` is non-empty, the helm branch of `templatePatch`
     appends `$overlay/<overlayPath>/<name>.yaml` **after** the existing
     `$values/...` file, sets `ignoreMissingValueFiles: true`, and adds a third
     source `{repoURL: overlayRepoUrl, targetRevision: overlayRevision, ref: overlay}`.

4. **Terraform.** `terraform/argocd.tf` adds the three keys to the existing
   `git/values` `merge()` (next to `codeRepoUrl`/`codeRevision`) and, when
   `argocd_github_token` is set and the overlay repo is not the code repo,
   a second `repository` Secret for it (same pattern as the code repo Secret).

5. **Precedence (Helm, low to high):** `$values` file, then `$overlay` file,
   then the ApplicationSet `valuesObject` (`global.baseDomain`,
   `global.tsSuffix`, the optional `homepage` block). The overlay therefore
   cannot change the cluster parameters of ADR-035. Maps merge deeply; a
   list in the overlay replaces the whole list from the module.

6. **Scope.**
   - In: helm apps of `homelab` (`sourceKind: helm`).
   - Out: directory apps (they keep `argocd_app_source_overrides`) and the
     `hermes-roster` ApplicationSet. Both can follow in a later ADR.

7. **First use (consumer side, not part of this repo's change):** a Homepage tile
   for the relay is `overlay/app-t3-relay.yaml` in the consumer:

   ```yaml
   ingress:
     main:
       annotations:
         gethomepage.dev/enabled: "true"
         gethomepage.dev/name: T3 Relay
         gethomepage.dev/group: Tools
         gethomepage.dev/icon: <icon>
         gethomepage.dev/description: T3 Connect relay
         gethomepage.dev/href: "https://t3-relay{{ .Values.global.tsSuffix }}.{{ .Values.global.baseDomain }}"
         gethomepage.dev/pod-selector: app.kubernetes.io/instance=app-t3-relay
   ```

   The module's own `ingress.main.annotations` (the Tailscale annotation) stay,
   because maps merge. ADR-038 "No Homepage tile" remains true for the module
   defaults.

## Consequences

- **Consumers can tune any helm app from their own repo.** No fork, no module
  release per tweak. The consumer decides the overlay revision.
- **Upgrade coupling.** An overlay file can override a key whose meaning
  changes in a module release. The pin of the module and the overlay revision
  move independently; the consumer owns that risk. Document in
  `docs/forking.md`.
- **Argo CD reads one more repo.** A private consumer repo needs a repository
  credential; `argocd_github_token` must be allowed to read it (not verified
  for `homelab-infra`). The code repo Secret is not reused.
- **Three sources per helm Application when on.** Documented limit: more than
  2 to 3 `sources` "is almost certainly abusing" the feature; this stays at 3.
- **No new Terraform-owned Argo objects**, so ADR-003 is untouched.
- **Secrets:** an overlay is plain values in Git. ADR-005 still applies: no
  passwords in overlay files; use `SopsSecret` and `existingSecret`.
- **Reloader (ADR-015) and OIDC:** not affected. No new workload mounts a
  Secret or ConfigMap, and no new app needs authentication; both were
  considered and are out of scope.
- **Edition gate:** Argo CD (open source) multi-source with `ref` is a core
  feature; no paid edition involved.
- **Unverified:** `ignoreMissingValueFiles` behaviour on Argo CD 3.1.9;
  whether a missing overlay repo revision fails the whole Application sync or
  only that app (it should fail only that app).

## Test plan

- `scripts/check-homepage-appset.sh`: add a case with overlay off (render is
  byte-identical to today) and one with overlay on (third source, extra
  `valueFile`, `ignoreMissingValueFiles`); the generator `values` need the three
  new keys in the sample.
- `terraform validate` and `plan` of `examples/complete`: overlay off gives no
  diff; overlay on only adds the three `git/values` keys (and the credential
  Secret when a token is set).
- Live on k3d (`examples/complete`): an overlay repo with
  `app-t3-relay.yaml`; the Ingress gets the `gethomepage.dev/*` annotations
  next to the Tailscale one, Homepage shows the tile, an app without an overlay
  file stays Synced and Healthy, and `helm template` of the rendered sources
  shows `global.*` from `valuesObject` winning over the overlay.
- Docs: `docs/forking.md` and `examples/complete` README describe the
  variables and the file convention.
