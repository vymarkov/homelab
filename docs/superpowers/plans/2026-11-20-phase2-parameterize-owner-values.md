# ADR-034 Phase 2: parameterize owner values Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or
> superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Inside `k8s-homelab`, make the code repo URL and revision a parameter, remove owner-specific defaults from the
Terraform module, and add a CI guard so owner identifiers outside a classified allowlist cannot return, all with no
change to the live prod cluster.

**Architecture:** Extend the ADR-035 mechanism. Git keeps working defaults (the current URL, `HEAD`) in the
ApplicationSet generator `values`; `templatePatch` reads them as `.values.*`; Terraform overrides them with kustomize
JSON6902 patches on the `root` Application and sets `repoURL`/`targetRevision` on `root` itself. A bash guard classifies
every remaining owner identifier.

**Tech Stack:** bash + `yq` + `kustomize` + Go (`scripts/homepage-appset-render`), Terraform, Argo CD ApplicationSet
(go-template), GitHub Actions. Run everything inside `devbox shell` / `devbox run --`.

**Spec:** `docs/superpowers/specs/2026-11-20-public-homelab-repo-design.md` (approved 2026-11-20, approach A). Read it
and `docs/decisions/ADR-034-public-homelab-repo.md` first.

## Decisions that deviate from or narrow the spec

- **No Helm chart for `argocd/bootstrap`** (owner choice 2026-11-20): spec Design 3 is replaced by the ADR-035 mechanism
  above. Update the spec in Task 6.
- **Only `code_repo_url` / `code_revision` in Phase 2.** `values_repo_url`, `values_revision`, the `$code` ref and the
  overlay generator need the second source, which belongs to Phase 5 (#121). Adding them now would point `ref: values`
  at a repo that does not yet hold the defaults.
- **Open profile enum and the `op: test` profile guards are deferred to Phase 5.** They only matter when the overlay
  lives in a consumer repo.
- **Terraform input for the code repo reuses `argocd_github_repo_url`** (default stays this repo's URL); new input
  `argocd_code_revision` (default `"HEAD"`).

## Global Constraints

- Application names must not change (re-point, not recreate); `terraform plan` on the owner root: 0 destroy.
- Plain `kubectl apply -f argocd/root-app.yaml` must still work: every generator and list element carries the Git
  defaults, because `goTemplateOptions: missingkey=error`.
- Do NOT add any `variable` block under `examples/` (AGENTS.md). New inputs go in `terraform/variables.tf` with a
  prod-safe default.
- Run `terraform fmt` on the listed `.tf` files only (not `terraform.enc.tfvars`).
- Conventional-commit messages (`conventional-commits.yaml` enforces).
- Required before "done" (AGENTS.md): live k3d verify, Task 7. If Docker/k3d is unavailable, stop and say so.
- Do not commit secrets or decrypted files.

## Review Focus

1. `argocd_code_revision` empty or unset must render `HEAD`, never an empty `targetRevision` (test in Task 3).
2. A hermes-roster list element or a generator missing the new keys fails every Application with `missingkey=error`
   (asserted in Tasks 2 and 3).
3. A URL without `.git`, or an `ssh://` URL, must pass through verbatim (render test in Task 2).
4. Removing a Terraform default changes the owner plan unless `homelab-infra` already sets the value: owner gate in
   Task 5.
5. The zero-diff proofs in `check-features-overlays.sh` compare against `origin/master`; an un-normalized
   `templatePatch` edit fails CI (Tasks 2 and 4).

## File structure

| File                                                                        | Responsibility                                                                           |
| --------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------- |
| `scripts/check-owner-identifiers.sh` (new)                                  | Guard: scan tracked files for owner identifiers against the allowlist                    |
| `scripts/owner-identifiers.allowlist` (new)                                 | `category<TAB>path` rows; categories `self-ref`, `owner-only`, `deployment-data`, `todo` |
| `scripts/test-check-owner-identifiers.sh` (new)                             | Fixture tests for the guard                                                              |
| `.github/workflows/owner-identifiers.yaml` (new)                            | Runs the two scripts (copy of `terraform-module.yaml` shape)                             |
| `argocd/bootstrap/applicationset.yaml`, `hermes-roster-applicationset.yaml` | New generator `values` keys; `templatePatch` uses them                                   |
| `terraform/argocd.tf`, `terraform/variables.tf`                             | Root app override, generator patches, `argocd_code_revision`                             |
| `scripts/check-argocd-code-repo.sh` (new)                                   | Asserts patch paths and Git defaults agree                                               |
| `scripts/check-homepage-appset.sh`, `scripts/check-features-overlays.sh`    | Extended for the new keys / normalization                                                |

---

### Task 1: Owner-identifier guard with a baseline allowlist

**Files:**

- Create: `scripts/check-owner-identifiers.sh`, `scripts/owner-identifiers.allowlist`,
  `scripts/test-check-owner-identifiers.sh`, `.github/workflows/owner-identifiers.yaml`

**Interfaces:**

- Produces: `check-owner-identifiers.sh [--final] [ROOT]` (exit 0 ok, 1 on any violation). Patterns:
  `vymarkov|lazyorange|tailc64409|192\.168\.8\.231`. Scope: `git ls-files` minus `docs/**`, `*.md`, `*.lock`,
  `*lock.json`, `.worktrees/**`. Violations: (a) a file with a hit and no allowlist row; (b) an allowlist row whose file
  has no hit or does not exist (stale); (c) with `--final`, any `todo` row.

- [ ] **Step 1: Branch.** After PR #125 merges, `git switch -c feat/adr-034-phase2-parameterize origin/master`.
- [ ] **Step 2: Write `test-check-owner-identifiers.sh`** (pattern of `scripts/test-check-terraform-module.sh`; each
      case builds a temp `git init` repo and calls the guard with `ROOT`). Cases and expected exit:
      `clean repo, empty allowlist` 0; `unlisted hit` 1; `listed hit` 0; `stale row` 1; `todo row without --final` 0;
      `todo row with --final` 1; `hit only in docs/x.md` 0.
- [ ] **Step 3: Run it; expected FAIL** (script missing).
- [ ] **Step 4: Implement `check-owner-identifiers.sh`** with `git grep -lIE` and `comm` against the sorted allowlist
      paths. Print each violation as `<kind>: <path>` to stderr.
- [ ] **Step 5: Run the test; expected PASS.**
- [ ] **Step 6: Generate the baseline.** `scripts/check-owner-identifiers.sh --list` is not needed: build
      `owner-identifiers.allowlist` once from `git grep -lIE` output and classify by this rule table (the implementer
      assigns each file):

| Category          | Rule                                                                                      | Files (current)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                      |
| ----------------- | ----------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `self-ref`        | repo URL, or image/registry path of an artifact built from this repo by its own workflows | `argocd/root-app.yaml`, both ApplicationSets (URL default), `scripts/check-features-overlays.sh`, `scripts/homepage-appset-render/go.mod`, `.github/workflows/{backstage-image,build-gha-runner-image,build-verdaccio-image,devcontainer-build-and-push,devcontainer-prebuild}.yml`, `backstage/{Dockerfile,justfile}`, `argocd/apps/backstage/values.yaml`, `argocd/platform/gha-runner-scale-set/values.yaml`, `scripts/check-gha-runners.sh`, `terraform/{backstage,gha-runners}.tf`, `.devcontainer/{Dockerfile,devcontainer.json,devcontainer.build.json}`, `coder/templates/kubernetes/main.tf`, `terraform/modules/cursor-self-hosted-agents/{variables.tf,start.sh,tests/replicas.tftest.hcl}` (image + workspace URL lines) |
| `owner-only`      | personal or owner-hardware tooling; excluded from the Phase 1 copy                        | `.cursor/*`, `catalog-info.yaml`, `.github/workflows/runner-probe.yaml`, `devbox.json`, `backstage/app-config.yaml`, `backstage/plugins/**`                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                          |
| `deployment-data` | owner values that move to `homelab-infra` in Phase 5                                      | `argocd/apps/onetimesecret/values-prod.yaml`, `helm/charts/verdaccio/values.yaml` (npm scope), `examples/complete/main.tf`, `examples/disaster-recovery/main.tf`                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                     |
| `todo`            | fixed by a later task, then reclassified or removed                                       | both ApplicationSets (annotation keys, Task 4), `terraform/variables.tf` and the cursor module files (Task 5)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                        |

- [ ] **Step 7: Add the workflow** (triggers `push` to master and `pull_request`, `ubuntu-latest`, runs
      `bash scripts/test-check-owner-identifiers.sh` then `bash scripts/check-owner-identifiers.sh`).
- [ ] **Step 8: Run the guard on the tree; expected exit 0.** Commit:
      `ci(guard): classify owner identifiers with an allowlist (ADR-034 phase 2)`.

---

### Task 2: ApplicationSets read the code repo URL and revision from values

**Files:**

- Modify: `argocd/bootstrap/applicationset.yaml` (generator `values` block, `templatePatch` `- repoURL:` and `repoURL:`
  lines), `argocd/bootstrap/hermes-roster-applicationset.yaml` (list element, `templatePatch` source)
- Modify: `devbox.json`, `devbox.lock` (Step 0)
- Modify: `scripts/check-homepage-appset.sh`, `scripts/check-features-overlays.sh` (default-values map near the
  `render_patches` loop, and the regex ending `ref: values)`)

**Interfaces:**

- Produces: generator `values` keys `codeRepoUrl` (default `https://github.com/vymarkov/k8s-homelab.git`) and
  `codeRevision` (default `HEAD`) on the `homelab` merge generator and on the hermes list element. `templatePatch` uses
  `{{ .values.codeRepoUrl | toJson }}` / `{{ .values.codeRevision | toJson }}` (hermes: `.codeRepoUrl` /
  `.codeRevision`) on the helm `ref: values` source and the directory source.
- Task 3 consumes these exact key names.

- [ ] **Step 0: Toolchain.** `check-homepage-appset.sh` builds `scripts/homepage-appset-render` (Go) and
      `check-features-overlays.sh` calls `kustomize`, so devbox must provide both: `devbox.json` gains `go@1.24` (>=
      `go.mod` `go 1.24.4`) and `kustomize@5.7.0` (same as the `homepage-checks.yaml` CI install); run `devbox install`
      and commit `devbox.json` + `devbox.lock` as `build(devbox): add go and kustomize`. Verify:
      `devbox run -- sh -c 'go version && kustomize version'`.
- [ ] **Step 1: Extend `check-homepage-appset.sh` first (test).** Add the keys to `gen_values`; add assertions that the
      rendered `plain` item has `.spec.sources[1].repoURL == "https://example.test/code.git"` and
      `.targetRevision == "v9.9.9"`, the `directory` item `.spec.source.repoURL`/`.targetRevision` likewise, and a case
      with sample URL `git@example.test:x/y` (no `.git`) rendered verbatim.
- [ ] **Step 2: Run `devbox run -- bash scripts/check-homepage-appset.sh`; expected FAIL.**
- [ ] **Step 3: Edit the two ApplicationSets** as described under Interfaces. Do not touch the three generator
      `repoURL:` lines (Terraform patches them, Task 3). Update the header comment of `applicationset.yaml` to list the
      new keys.
- [ ] **Step 4: Update `check-features-overlays.sh`:** add
      `"codeRepoUrl": "https://github.com/vymarkov/k8s-homelab.git", "codeRevision": "HEAD"` to the default `.values`
      map; change the regex to end at `- repoURL: \{\{ \.values\.codeRepoUrl \| toJson \}\}`; in `without_generators`,
      rewrite the two `{{ .values.code* | toJson }}` expressions back to the literal URL/`HEAD` on the current side so
      the diff against `origin/master` stays zero. Same for the hermes `.codeRepoUrl` form.
- [ ] **Step 5: Run `bash scripts/check-homepage-appset.sh` and
      `bash scripts/check-features-overlays.sh --against origin/master`; expected `ok`.**
- [ ] **Step 6: Commit** `refactor(argocd): read code repo URL and revision from generator values`.

---

### Task 3: Terraform supplies the code repo URL and revision

**Files:**

- Modify: `terraform/argocd.tf` (`argocd_root_kustomize_patches`, `argocd_root_app`), `terraform/variables.tf`
- Create: `scripts/check-argocd-code-repo.sh`; wire into `.github/workflows/homepage-checks.yaml` paths and steps

**Interfaces:**

- Consumes: Task 2 key names.
- Produces: `variable "argocd_code_revision"` (string, default `"HEAD"`); local
  `argocd_code_revision_effective = var.argocd_code_revision == "" ? "HEAD" : var.argocd_code_revision`. The `root`
  Application gets `spec.source.repoURL = var.argocd_github_repo_url` and
  `spec.source.targetRevision = local.argocd_code_revision_effective`. Patches (JSON6902 `replace`): `homelab`
  generators 0 and 1 `git/repoURL` and `git/revision`; `homelab` generator-0 `git/values` map gains `codeRepoUrl`,
  `codeRevision`; `hermes-roster` matrix generator 0 `git/repoURL`, `git/revision`, and list element `0/codeRepoUrl`,
  `0/codeRevision`. Confirm each hermes path against the file before writing.

- [ ] **Step 1: Write `check-argocd-code-repo.sh`** (grep/`yq` style like `check-homepage-tf.sh`). Assertions: each
      patch path above exists in the Git YAML (`yq -e`); the Git default of every `codeRepoUrl`/`repoURL` equals the
      `root-app.yaml` URL; no literal `https://github.com/vymarkov` remains inside any `templatePatch`; `argocd.tf`
      references `argocd_github_repo_url` and `argocd_code_revision_effective`; `variables.tf` declares
      `argocd_code_revision` with default `"HEAD"`.
- [ ] **Step 2: Run; expected FAIL.**
- [ ] **Step 3: Implement** in `argocd.tf` and `variables.tf` per Interfaces. Extend the existing
      `argocd_root_kustomize_patches` list (it already patches `homelab` generator-0 `git/values` with
      `baseDomain`/`tsSuffix`/cloudflare keys: `merge()` the two new keys into that same map, do not add a second patch
      for the same path). Update the `argocd_github_repo_url` description (now: "Git repo URL of the code repo: Argo CD
      credential Secret, `root` source and ApplicationSet generators").
      `terraform fmt terraform/argocd.tf terraform/variables.tf`.
- [ ] **Step 4: Run the script, `terraform -chdir=terraform validate` (inside devbox, after
      `terraform init -backend=false` if needed), `bash scripts/check-terraform-module.sh`; expected pass.**
- [ ] **Step 5: Early k3d smoke (patches apply for real).** A wrong JSON6902 path only fails in Argo CD's kustomize
      build, so check it now, not in Task 7. `just k3d-up` → `eval "$(just k3d-env)"` →
      `terraform -chdir=examples/complete init && apply` (literals only in `main.tf`, no new `variable`). Expected:
      `kubectl -n argocd get applicationset homelab hermes-roster -o jsonpath='{..codeRepoUrl}'` prints the URL, and
      `kubectl -n argocd get app root -o jsonpath='{.status.conditions}'` has no `ComparisonError`/kustomize error. If
      Docker/k3d is unavailable, stop and say so.
- [ ] **Step 6: Commit** `feat(terraform): argocd_code_revision and code repo URL for root and ApplicationSets`.

---

### Task 4: Drop the owner prefix from Application annotation keys

**Files:**

- Modify: `argocd/bootstrap/applicationset.yaml`, `argocd/bootstrap/hermes-roster-applicationset.yaml`,
  `scripts/check-features-overlays.sh`

**Interfaces:**

- Renames `k8s-homelab.vymarkov/gitops-toggle` → `homelab/gitops-toggle` and `k8s-homelab.vymarkov/source-kind` →
  `homelab/source-kind`. A repo-wide `git grep` (excluding `docs/`) found no readers outside the two files; re-run it as
  Step 1.

- [ ] **Step 1: `git grep -n "k8s-homelab.vymarkov" -- . ':!docs'`; expected hits only in the two ApplicationSets.**
- [ ] **Step 2: Rename.** In `without_generators` map the new keys back to the old ones on the current side (zero-diff
      vs master).
- [ ] **Step 3: Run `check-features-overlays.sh --against origin/master`; expected `ok`.**
- [ ] **Step 4: Commit** `refactor(argocd): remove owner prefix from Application annotation keys`.

---

### Task 5: Remove owner defaults from the Terraform module (owner gate)

**Files:**

- Modify: `terraform/variables.tf` (`pocketid_immich_callback_urls` default; `cursor_self_hosted_agents_config` default
  `dotfiles_repo_url`), `terraform/modules/cursor-self-hosted-agents/variables.tf`, `.../start.sh`,
  `.../tests/replicas.tftest.hcl`

**Interfaces:**

- `pocketid_immich_callback_urls` default becomes `[]`. `dotfiles_repo_url` default becomes `""`; an empty value means
  skip dotfiles in `start.sh` (guard with `[ -n "$DOTFILES_URL" ]`; read the script first). `examples/*/main.tf` keep
  their literals (`deployment-data`).

- [ ] **Step 1: OWNER GATE.** Do not merge until `homelab-infra` sets both inputs explicitly and its `terraform plan`
      shows no diff for them. Record the confirmation in the PR body.
- [ ] **Step 2: Add `terraform test` assertions** in the cursor module tests: `dotfiles_repo_url = ""` plans without
      error and yields no dotfiles env.
- [ ] **Step 3: Run `terraform -chdir=terraform/modules/cursor-self-hosted-agents test`; expected FAIL, then implement,
      then PASS.**
- [ ] **Step 4: Commit** `refactor(terraform): remove owner-specific defaults from module inputs`.

---

### Task 6: Close the allowlist and update the docs

**Files:**

- Modify: `scripts/owner-identifiers.allowlist`, `.github/workflows/owner-identifiers.yaml`,
  `docs/superpowers/specs/2026-11-20-public-homelab-repo-design.md`, `docs/decisions/ADR-034-public-homelab-repo.md`,
  `docs/agents/argocd.md`

- [ ] **Step 1: Reclassify or delete every `todo` row** (after Tasks 4-5 the ApplicationSets stay `self-ref`; the module
      files leave the list). Run `bash scripts/check-owner-identifiers.sh --final`; expected exit 0.
- [ ] **Step 2: Make CI call `--final`.**
- [ ] **Step 3: Docs.** Spec Design 3: replace "becomes a small Helm chart" with the ADR-035 mechanism and the Phase
      2/Phase 5 split above. ADR-034 Phase 2 row: link the allowlist as the Phase 1 exclusion manifest (`owner-only`,
      `deployment-data`). `docs/agents/argocd.md`: document `argocd_github_repo_url`, `argocd_code_revision`, and that
      plain `kubectl apply` of `root-app.yaml` drops the patches (as ADR-035 already says).
- [ ] **Step 4: Commit** `docs(adr): record phase 2 outcome and owner-identifier allowlist`.

---

### Task 7: Live verification (required before done)

No new files. Record commands and outcomes in the PR body (no secrets).

- [ ] **Step 1:** `just k3d-up` → `eval "$(just k3d-env)"` → `kubectl get nodes` shows `Ready`.
- [ ] **Step 2:** `terraform -chdir=examples/complete init && plan && apply`. Expected: root `Application` created with
      `spec.source.repoURL` = the URL above and `targetRevision: HEAD`.
- [ ] **Step 3: Smoke the new behavior.** Temporarily (uncommitted) set the module input
      `argocd_code_revision = "<this branch>"` as a **literal** in the `module` block of `examples/complete/main.tf` (do
      NOT add a `variable` under `examples/`, AGENTS.md), re-apply, then

  ```bash
  kubectl -n argocd get applications -o jsonpath=\
    '{range .items[*]}{.metadata.name}{" "}{.spec.sources[*].targetRevision}{.spec.source.targetRevision}{"\n"}{end}'
  ```

  Expected: code-repo sources show the branch; chart-version sources are unchanged. Revert the edit.

- [ ] **Step 4: Empty revision falls back to `HEAD`** (Review Focus 1). Temporarily set the same literal to `""`,
      re-apply, then `kubectl -n argocd get app root -o jsonpath='{.spec.source.targetRevision}'` and the Step 3
      jsonpath over all Applications. Expected: `HEAD` everywhere, no empty `targetRevision`. Revert the edit.
- [ ] **Step 5: Plain `kubectl apply` of `root-app.yaml` still works** (Global Constraint, `missingkey=error`). Use a
      throwaway Application, not the Terraform-managed `root` (plain `kubectl patch/apply` on `root` breaks the next
      `terraform apply`, AGENTS.md):
      `yq '.metadata.name="root-plain" | .spec.source.kustomize = null' argocd/root-app.yaml | kubectl apply -f -`, wait
      for sync, then

  ```bash
  kubectl -n argocd get applicationset homelab hermes-roster -o jsonpath=\
    '{range .items[*]}{.metadata.name}{" "}{.status.conditions[?(@.type=="ErrorOccurred")].status}{"\n"}{end}'
  ```

  Expected: no `ErrorOccurred=True` (no `missingkey` error). Then `kubectl -n argocd delete app root-plain`. If this
  isolation is not feasible on k3d (two roots fight over the same ApplicationSets), skip only with a written reason in
  the PR body.

- [ ] **Step 6:** `kubectl -n argocd get applications`: relevant apps `Synced`/`Healthy`.
- [ ] **Step 7: Owner prod checklist (hand-off, not run here).** In `homelab-infra`: `terraform plan` shows only an
      in-place update of `root` (added patches, same URL, `HEAD`), 0 destroy; after apply,
      `kubectl -n argocd get app root -o yaml` matches; all apps stay `Synced`.
