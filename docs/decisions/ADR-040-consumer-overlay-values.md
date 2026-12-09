# ADR-040: Consumer overlay values for Argo CD helm apps

- Status: Proposed — implemented on `master` (ADR #141, mechanism #142,
  directory apps #143); see
  [Implementation notes](#implementation-notes-2026-12-09). Owner accept still
  required per `.agents/skills/writing-an-adr`.
- Date: 2026-12-01 (implementation notes 2026-12-09)
- Deciders: owner
- Related:
  - [ADR-002](ADR-002-argocd-gitops-minimal-terraform.md) / [ADR-003](ADR-003-two-command-platform-bootstrap.md) (Argo CD owns day-2 apps; `root` is the only Terraform-owned Application)
  - [ADR-013](ADR-013-homepage-dashboard.md) (Homepage tiles from Ingress annotations)
  - [ADR-034](ADR-034-public-homelab-repo.md) (public repo, private deployments consume it)
  - [ADR-035](ADR-035-argo-cluster-parameters.md) (cluster parameters in generator values)
  - [ADR-038](ADR-038-t3-relay-k3d.md), [ADR-039](ADR-039-t3-relay-main-module.md) (T3 relay; ADR-038 decided "No Homepage tile")
  - [ADR-005](ADR-005-sops-in-cluster.md) (day-2 secrets via `SopsSecret`), [ADR-015](ADR-015-stakater-reloader.md) (Reloader)
  - [ADR-026](ADR-026-verdaccio-npm-registry.md) (profile `valueFiles` layering), [ADR-033](ADR-033-prefer-git-over-runtime-scripts.md) (Git over runtime mutators)
  - `argocd/bootstrap/applicationset.yaml`, `terraform/argocd.tf`

## Context

A deployment repo (the private `homelab-infra`) consumes this repo as a pinned
Terraform module (`ref=vX.Y.Z`). Argo CD reads `argocd/` from the code repo
(`argocd_github_repo_url`) at `argocd_code_revision`, a separate input that
defaults to `HEAD`. Whatever that revision is, every file Argo reads for a
module app lives in this public repo, so a consumer-specific value can only be
added here, for every consumer at once.

The consumer's first concrete need: a Homepage tile for `app-t3-relay`. The
tile is only Ingress annotations in the chart values, but the values live in
`argocd/apps/t3-relay/values.yaml` in this repo. The general need is wider: any
consumer-specific value (annotations, resources, extra env, node selectors)
for any module app, without forking and without a module release per tweak.

**Goal: the module stays consumer-neutral.** This repo is a public module that
any number of deployments consume (ADR-034); `homelab-infra` is one of them.
The mechanism must not name, default to, or assume any consumer's repository,
Git host or credential. Every consumer-specific input (which repo, which
revision, which apps) comes from that consumer's own root module. With no
input, rendered Applications are byte-identical to today. A design that puts a
consumer's URL into `argocd/` or into a module default fails this goal, even
if it works for one deployment.

What the module gives a consumer today (`terraform/variables.tf`):

- `argocd_app_enable_overrides`: turns an app on by name, nothing else. It is
  one extra `list` generator in the `merge` of the `homelab` ApplicationSet,
  keyed by `name` (`terraform/argocd.tf`).
- `argocd_app_source_overrides`: replaces the source of a **directory** app
  only. The helm branch of `templatePatch` reads `.values.codeRepoUrl` and
  ignores `sourceRepoUrl`, so it does not apply to helm apps.
- `argocd_features_profile`: a closed list (`prod`, `k3d`,
  `disaster-recovery-test`).

The ApplicationSet `homelab` and its generator patches are built inside the
module and applied through the `root` Application's kustomize patches. The
only helm values extension point is a row's `valueFiles` list in a profile
overlay (`features.<profile>.yaml`, ADR-026; `app-onetimesecret` uses
`values-prod.yaml`). Those files resolve against `$values`, the code repo, so
they too live in this repo. There is no extension point for values held by
the consumer.

The module's `homepage:` element block (rendered through `valuesObject` for
`app-template` apps) also produces these annotations, but it is read from
`features.yaml` in this repo, so a consumer reaches it only through a module
release. That is the gap this ADR closes.

### Versions

The Argo CD **server** is whatever the `argo-cd` chart in `terraform/argocd.tf`
installs: chart `9.3.7`, appVersion **v3.2.6** (argo-helm `Chart.yaml`;
confirmed on the k3d sandbox 2026-12-01: `quay.io/argoproj/argocd:v3.2.6`). The `3.1.9` in `devbox.json` is only the `argocd`
**CLI**. Everything below is to be confirmed against 3.2 (docs
`argo-cd.readthedocs.io/en/release-3.2/`), and on a live k3d cluster, before
acceptance.

### What was checked in the Argo CD documentation (2026-12-01)

Pages under `argo-cd.readthedocs.io/en/stable/` and `release-3.1/`. The
`stable` pages state no version, so re-read the `release-3.2` ones.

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
- **`helm.ignoreMissingValueFiles`** exists since v2.3 and is defined under
  `spec.sources[].helm` in the 3.1 CRD. No page says whether it covers a
  `$ref` file from another repository. **This ADR does not rely on it** (see
  Decision 3).
- **Chart templating in annotations works for this chart.** A `{{ .Values.global.* }}`
  expression in an Ingress annotation value is already rendered by
  `app-template` (`gethomepage.dev/href` in `argocd/apps/onetimesecret/values.yaml`).

## Options

1. **Overlay values repo via a `ref` source on every helm app.** The
   ApplicationSet adds one more `ref` source (consumer repo) and one more
   `valueFile` to all helm apps; a missing file is tolerated through
   `ignoreMissingValueFiles`. Rejected: it depends on a behaviour the docs do
   not confirm for `$ref` files, and a wrong revision or credential breaks the
   sync of **every** helm app, platform apps included.
2. **Overlay values repo, opt-in per app (chosen).** Same mechanism, but the
   extra source and value file are added only to apps the consumer lists by
   name (`argocd_overlay_apps`), through a name-keyed `list` generator, the
   same shape as `argocd_app_enable_overrides`. Official mechanism for "values
   from another repo"; no new object kinds; blast radius is the listed apps.
3. **Arbitrary element overrides** (`argocd_app_element_overrides`, a map of
   app name to extra `features.yaml` keys, merged by name like
   `argocd_app_enable_overrides`). Lets the consumer set a `homepage:` block
   and any other element key. Narrow: it only reaches what `templatePatch`
   already reads, so every new tweak needs a template change and a release.
4. **Fork the repo.** Rejected: ADR-034 makes this repo reusable as-is.
5. **Terraform `kubernetes_annotations` on the live Ingress** from the
   consumer. Argo's SSA would likely leave the extra annotations alone, but
   it puts an Argo-owned object under Terraform, contradicts ADR-003 for
   day-2 apps, and fails on a cluster where the Ingress does not exist yet.
6. **A second Application (partial manifest, SSA) from the consumer repo.**
   Works without a module change in principle, but needs the consumer's own
   `Application` bootstrapped outside the root, and shared-resource ownership
   is undocumented (see above). Not a general values mechanism.
7. **The consumer owns its own `root` Application** and copies this module's
   kustomize patches. Rejected: duplicates internal logic (base domain, ts
   suffix, enable overrides) that breaks silently on a module bump.
8. **Terraform map of values** (`argocd_app_helm_values`, app name to YAML
   string, injected as a `valuesObject` patch). No second repo, no credential,
   no missing-file semantics. Rejected: values become tfvars and every tweak
   needs a `terraform apply` instead of a `git push` (ADR-033 prefers Git for
   GitOps state), and the `root` patch grows with the content.
9. **Profile `valueFiles` in this repo** (existing ADR-026 mechanism: a row in
   `features.prod.yaml` with `valueFiles: [values-prod.yaml]` and the file next
   to the app's `values.yaml`). No code change at all. Rejected: the values
   live in this public repo and apply to every consumer of the profile, which
   fails the consumer-neutral goal; private values cannot be expressed.

## Decision

1. **Overlay values repo, opt-in per app.** Four new module variables, all
   optional:

   | Variable | Default | Meaning |
   | --- | --- | --- |
   | `argocd_overlay_repo_url` | `""` | Consumer repo with value files. Empty = feature off, rendered Applications unchanged. |
   | `argocd_overlay_revision` | `"HEAD"` | Revision of that repo (consumer pins it independently of `argocd_code_revision`). |
   | `argocd_overlay_path` | `"overlay"` | Directory in that repo. |
   | `argocd_overlay_apps` | `[]` | Application names (`features.yaml` `name`) that get the overlay. Empty = feature off. |

   A `validation`/`precondition` rejects a non-empty `argocd_overlay_apps` with
   an empty `argocd_overlay_repo_url`.

2. **File convention.** For each listed **helm** app, the file is
   `<argocd_overlay_path>/<Application name>.yaml` (for example
   `overlay/app-t3-relay.yaml`). A consumer with several clusters keeps one
   overlay repo and gives each deployment its own `argocd_overlay_path`
   (`overlay/prod`, `overlay/staging`).

3. **A missing file is an error, on purpose.** The ADR does not set
   `ignoreMissingValueFiles`: the app is listed because the consumer wants a
   file, so a typo or a file not yet pushed fails that one app loudly
   (ComparisonError) instead of silently doing nothing. The consumer pushes the
   overlay file before adding the name to `argocd_overlay_apps`.

4. **ApplicationSet.** `argocd/bootstrap/applicationset.yaml`:
   - generator `values` gain `overlayRepoUrl`, `overlayRevision`,
     `overlayPath`, empty by default so `missingkey=error` still renders;
   - the helm branch of `templatePatch` checks `hasKey . "overlayValues"` (set by
     the name-keyed list generator, like `homepage`); when true and
     `overlayRepoUrl` is non-empty it appends `$overlay/<overlayPath>/<name>.yaml`
     **after** the existing `$values/...` file and adds a third source
     `{repoURL: overlayRepoUrl, targetRevision: overlayRevision, ref: overlay}`.
     Apps not listed render exactly as today.

5. **Terraform.** `terraform/argocd.tf`:
   - adds the three string keys to the existing `git/values` `merge()` (next to
     `codeRepoUrl`/`codeRevision`) **unconditionally**, empty when the feature is
     off: the patch replaces the whole `git/values` map, so a key left out
     would fail `missingkey=error`;
   - adds a second `list` generator to the `homelab` `merge` for
     `argocd_overlay_apps` (`{name, overlayValues = "true"}`), by the same
     pattern as `argocd_app_enable_override_ops`. The key is namespaced
     (`overlayValues`, not `overlay`) so it cannot collide with a future
     `features.yaml` field;
   - when `argocd_github_token` is set and the overlay repo is a GitHub HTTPS
     URL (`https://github.com/…`) other than the code repo (compared
     case-insensitively, without `.git`), a second `repository` Secret
     (`repo-overlay`) with the same pattern as `repo-k8s-homelab`. The token is
     a GitHub token, so it is never sent to another host or to an SSH URL. This
     is a convenience for consumers whose overlay repo sits on GitHub and is
     readable with that token.

6. **Bring your own credential.** The module does not require its token to
   reach the overlay repo. A consumer on another Git host, with an SSH key, a
   GitHub App, or a token it does not want to share with the code repo leaves
   `argocd_github_token` out of it and creates its own Argo CD `repository`
   (or `repo-creds`) Secret for `argocd_overlay_repo_url` in its own root module
   (ADR-005: TF-seeded or `SopsSecret`, never plain in Git). Argo CD matches the
   Secret to the source by URL. A public overlay repo needs no credential.

7. **Precedence and merge rules (Helm, low to high):** `$values` file, then
   `$overlay` file, then the ApplicationSet `valuesObject` (`global.baseDomain`,
   `global.tsSuffix`, the optional `homepage` block). Consequences for an
   overlay author:
   - **Maps merge deeply.** An overlay adds or changes single keys
     (`ingress.main.annotations.*`, `resources`, app-template `env` which is a
     map) and keeps the module's other keys.
   - **Lists replace.** A list in the overlay replaces the whole module list.
     In `argocd/apps/t3-relay/values.yaml` that is the container's `envFrom`
     and `ports`, `ingress.main.tls[].hosts` and `persistence.*.globalMounts`
     (`env`, `probes` and the Service `ports` are maps). To change one
     element the overlay copies the full list and owns it from then on.
   - **Cluster parameters win.** `global.*` from `valuesObject` cannot be
     changed by an overlay (ADR-035); they come from Terraform.
   - **Chart templating works in overlay strings** for `app-template` apps
     (`{{ .Values.global.tsSuffix }}`), as in the base files.
   - **Ingress host and `tls` are not overlay material** in practice: a new
     name needs a new Let's Encrypt certificate, which is rate-limited
     (`docs/agents/tailscale-certificates.md`).

8. **Scope.**
   - In: helm apps of `homelab` (`sourceKind: helm`) and directory apps whose
     `sourcePath` is a local Helm chart (for example `app-verdaccio`), named in
     `argocd_overlay_apps`. A directory app becomes multi-source (chart path +
     `ref: overlay`) with `$overlay/<overlayPath>/<name>.yaml` as
     `helm.valueFiles`.
   - Out: the `hermes-roster` ApplicationSet. A directory app that is not a
     Helm chart ignores the overlay file. It can follow in a later ADR.

9. **First use (consumer side, not part of this repo's change):**
   `argocd_overlay_apps = ["app-t3-relay"]` plus a Homepage tile as
   `overlay/app-t3-relay.yaml` in the consumer:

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
- **Small blast radius.** Only listed apps get the third source. A wrong
  overlay revision, a missing file, or a repo the token cannot read fails those
  apps and no others.
- **Upgrade coupling.** An overlay file can override a key whose meaning
  changes in a module release. The pin of the module and the overlay revision
  move independently; the consumer owns that risk. Document in
  `docs/forking.md`.
- **Names become a public contract.** Overlay files are keyed by Application
  name (`<name>.yaml`) and their content by the module's value keys
  (controller, container, Ingress and persistence names). Renaming any of them
  in the module silently detaches or misplaces a consumer's overlay: the
  listed name no longer matches, or the overlay writes to a key nothing reads.
  Such renames are breaking changes: the commit carries a `BREAKING CHANGE:`
  footer with the old and new name, so semantic-release (`.releaserc.yml`)
  lists it in `CHANGELOG.md` and bumps the version as a breaking release.
- **Argo CD reads one more repo.** A private consumer repo needs a repository
  credential, either `argocd_github_token` (if it can read that repo; not
  verified for `homelab-infra`) or the consumer's own Secret (Decision 6). The
  code repo Secret is not reused.
- **A typo in `argocd_overlay_apps` is silent.** The `merge` generator drops
  secondary elements whose `name` matches no base element (to confirm, see
  Unverified), and Terraform cannot validate names against the roster. A
  misspelt name does nothing instead of failing, the opposite of Decision 3.
  The consumer checks that the app shows three sources after the apply.
- **Three sources per listed Application** (chart, code repo, overlay repo):
  one more repo fetch per refresh for each listed app, none for the rest.
- **No new Terraform-owned Argo objects**, so ADR-003 is untouched.
- **Secrets:** an overlay is plain values in Git. ADR-005 still applies: no
  passwords in overlay files; use `SopsSecret` and `existingSecret`.
- **Reloader (ADR-015) and OIDC:** not affected. No new workload mounts a
  Secret or ConfigMap, and no new app needs authentication; both were
  considered and are out of scope.
- **Edition gate:** Argo CD (open source) multi-source with `ref` is a core
  feature; no paid edition involved.
- **Live results (Argo CD v3.2.6, k3d sandbox, 2026-12-01, branch
  `feat/adr-040-overlay-values`):**
  - overlay off: `terraform plan` changed only the `root` Application (three
    empty `git/values` keys, plus the revision under test); every Application
    kept its sync and health, `app-t3-relay` kept 2 sources;
  - overlay on, `argocd_overlay_path = "/examples/complete/overlay/"` (trimmed
    to `examples/complete/overlay`), overlay repo = code repo URL at the branch:
    no `repo-overlay` Secret planned; `app-t3-relay` got 3 sources
    (`ref: overlay` last) and Synced/Healthy; its Ingress carried the seven
    `gethomepage.dev/*` annotations next to the Tailscale one, with `href`
    rendered from `global.*`, so a `$ref` file from a separate source at its own
    revision works;
  - `platform-reloader` listed without a file: ComparisonError "no such file
    or directory … platform-reloader.yaml", health stayed Healthy, no other
    Application changed; it returned to Synced/Healthy with 2 sources once
    unlisted;
  - `app-does-not-exist` listed: no Application created, ApplicationSet
    conditions stayed clean (`ErrorOccurred False`);
  - **not verified:** a separate private overlay repo and whether
    `argocd_github_token` can read `homelab-infra` (the run used the public code
    repo URL); the Homepage tile in the UI (Homepage answers 307 behind Pocket ID
    login; the annotations it reads were checked on the Ingress).

## Implementation notes (2026-12-09)

*(Status above stays **Proposed** until the owner accepts the ADR.)*

| PR | What landed |
| --- | --- |
| [#141](https://github.com/vymarkov/k8s-homelab/pull/141) | ADR text (consumer-neutral, opt-in per app, missing file is an error). |
| [#142](https://github.com/vymarkov/k8s-homelab/pull/142) | `argocd_overlay_*` variables, ApplicationSet third `ref: overlay` source, `overlayValues` list generator, GitHub-only `repo-overlay` Secret, `examples/complete` passthrough (off by default), `overlay/app-t3-relay.yaml`, `scripts/check-argocd-overlay-tf.sh` and `check-homepage-appset.sh` cases. |
| [#143](https://github.com/vymarkov/k8s-homelab/pull/143) | Directory apps whose `sourcePath` is a local Helm chart (e.g. `app-verdaccio`): chart path + overlay `valueFiles`; `maxBodySize` in chart; example `overlay/app-verdaccio.yaml`. |

**Live k3d proof** for the helm path (`app-t3-relay`, three sources, Homepage
annotations on the Ingress) is under **Consequences** (2026-12-01,
`feat/adr-040-overlay-values`). A 2026-12-09 re-run on `master` was not repeated
here: CI covers renders (`check-homepage-appset.sh`,
`check-argocd-overlay-tf.sh`, `homepage-checks` workflow).

**Owner follow-ups (unchanged):** separate private overlay repo and whether
`argocd_github_token` can read it; BYO Argo `repository` Secret (Decision 6);
Homepage UI click-through (Ingress annotations were checked; Pocket ID blocks
the automated UI path).

## Test plan

- `scripts/check-homepage-appset.sh`: add a case with overlay off (render is
  byte-identical to today), one with overlay on for a listed helm app (third
  source, extra `valueFile`, no `ignoreMissingValueFiles`), and one where an
  unlisted helm app stays byte-identical with the overlay vars set. The
  generator `values` need the three new keys in the sample.
- `terraform validate` and `plan` of `examples/complete`, overlay off: a
  one-time in-place diff of the `root` Application (three empty `git/values`
  keys), and no change to any rendered Application. Overlay on (the
  `examples/complete` variables set in a local tfvars, see below): only the overlay keys, the list generator and, when a
  token is set, the `repo-overlay` Secret.
- Live on k3d (`examples/complete` with the overlay variables set, see
  below): an overlay repo with
  `app-t3-relay.yaml`; the Ingress gets the `gethomepage.dev/*` annotations
  next to the Tailscale one, Homepage shows the tile, an unlisted app stays
  Synced and Healthy, a listed app with a missing file fails alone, a name in
  `argocd_overlay_apps` that matches no app changes nothing and errors
  nowhere, and `helm template` of the rendered sources shows `global.*` from
  `valuesObject` winning over the overlay. The overlay repo must be reachable
  from inside the cluster (public repo or a git mirror).
- Own credential (Decision 6): with `argocd_github_token` unset, a private
  overlay repo plus a hand-made `repository` Secret for its URL syncs; without
  that Secret the listed app fails alone with a repo access error.
- Docs: `docs/forking.md` and `examples/complete` README describe the
  variables, the file convention and the order of operations (push the file,
  then list the app).

## `examples/complete` wiring (owner decision, 2026-12-01)

The repo rule is to ask before adding any `variable` under `examples/` and to
keep apps on by default there. The owner approved four passthrough variables
in `examples/complete/variables.tf`, **off by default**, wired to the module
in `examples/complete/main.tf`:

| Variable | Default |
| --- | --- |
| `argocd_overlay_repo_url` | `""` |
| `argocd_overlay_revision` | `"HEAD"` |
| `argocd_overlay_path` | `"overlay"` |
| `argocd_overlay_apps` | `[]` |

This is not an app toggle, so the "enabled by default" rule does not apply: a
default would have to name some consumer's repo, which the consumer-neutral
goal forbids. The live test sets them in a local, uncommitted
`terraform.tfvars` (or `-var`) for `examples/complete`; the default run stays
byte-identical for every rendered Application. Rejected alternative: an
uncommitted edit of `main.tf` per test, which leaves no repeatable way to run
the overlay path.
