# ADR-034 Phase 2: parameterize owner values Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or
> superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Inside `k8s-homelab`, make the code repo URL and revision a parameter and remove owner-specific defaults from
the Terraform module, with no change to the live prod cluster.

**Architecture:** Extend the ADR-035 mechanism. Git keeps working defaults (the current URL, `HEAD`) in the
ApplicationSet generator `values`; `templatePatch` reads them as `.values.*`; Terraform overrides them with kustomize
JSON6902 patches on the `root` Application and sets `repoURL`/`targetRevision` on `root` itself.

**Tech Stack:** bash + `yq` + `kustomize` + Go (`scripts/homepage-appset-render`), Terraform, Argo CD ApplicationSet
(go-template), GitHub Actions. Run everything inside `devbox shell` / `devbox run --`.

**Spec:** `docs/superpowers/specs/2026-11-20-public-homelab-repo-design.md` (approved 2026-11-20, approach A). Read it
and `docs/decisions/ADR-034-public-homelab-repo.md` first.

## What changes and how

### The problem today

The code repo URL `https://github.com/vymarkov/k8s-homelab.git` and revision `HEAD` are hard-coded in six places:
`root-app.yaml` (`spec.source`), three generator `git:` blocks (two in `homelab`, one in `hermes-roster`) and two
`templatePatch` sources (the helm `ref: values` source and the directory `source`). A second install (or a fork) cannot
point Argo CD at its own copy of the repo without editing tracked files. Two Terraform inputs and two annotation keys
also carry the owner's identity.

### The mechanism (reuses ADR-035, no new moving parts)

ADR-035 already passes `baseDomain`/`tsSuffix` this way: Git holds a working default, Terraform overrides it. Phase 2
adds two more keys to the same channel.

```text
                 Git default                         Terraform override
                 -----------                         ------------------
root Application spec.source.repoURL = <url>   <-  argocd_root_app (merge over root-app.yaml)
                 spec.source.targetRevision    <-  local.argocd_code_revision_effective
                                                      ("" -> "HEAD")
ApplicationSet   generators[*].git.repoURL     <-  JSON6902 `replace` patch (spec.source.kustomize.patches)
                 generators[0].git.values      <-  same patch: values map gains codeRepoUrl, codeRevision
                 list element (hermes)         <-  same patch: elements/0/codeRepoUrl, codeRevision
templatePatch    reads .values.codeRepoUrl     (no literal URL left in any template)
```

Flow at runtime: Terraform applies `root` with the patches → Argo CD builds `argocd/bootstrap` (or a profile) with
kustomize and applies the patches on top → the ApplicationSet controller renders every generated Application with
`.values.codeRepoUrl` / `.values.codeRevision` → each Application's code-repo source points at the configured repo and
revision. Chart-version sources (`chartRepo`, `chartVersion`) are not touched.

### Before / after (Task 1, `argocd/bootstrap/applicationset.yaml`)

```yaml
# generator values: two new keys with the current URL and HEAD as defaults
values:
  baseDomain: ""
  ...
  codeRepoUrl: https://github.com/vymarkov/k8s-homelab.git   # new
  codeRevision: HEAD                                         # new

# templatePatch (helm source and directory source)
- repoURL: https://github.com/vymarkov/k8s-homelab.git      # before
  targetRevision: HEAD
- repoURL: {{ .values.codeRepoUrl | toJson }}               # after
  targetRevision: {{ .values.codeRevision | toJson }}
```

`toJson` quotes the value, so a URL without `.git` or an `ssh://` / `git@host:x/y` URL passes through verbatim. The
`hermes-roster` list element gets the same keys, read as `.codeRepoUrl` (a list element has no `.values` prefix).

### Terraform side (Task 2, `terraform/argocd.tf`, `terraform/variables.tf`)

```hcl
variable "argocd_code_revision" {   # new input
  type    = string
  default = "HEAD"
}
locals { argocd_code_revision_effective = var.argocd_code_revision == "" ? "HEAD" : var.argocd_code_revision }
# argocd_root_app: spec.source.repoURL = var.argocd_github_repo_url; targetRevision = local...effective
# argocd_root_kustomize_patches: existing `homelab` patch map gets merge({ codeRepoUrl, codeRevision }, ...);
#   new `replace` ops for each generator git/repoURL + git/revision (homelab 0 and 1, hermes-roster 0)
```

`replace` fails the kustomize build if a generator path moves, so a refactor of the ApplicationSets cannot silently
disable the override (a missing leaf key is added silently, which is why `check-argocd-code-repo.sh` asserts the Git
keys exist). Kustomize patches apply after the profile overlay (`argocd/profiles/k3d`, `disaster-recovery-test`), so
those overlays keep working unchanged.

### Change inventory

| Task | What changes                                                     | Observable effect on the live prod cluster                         |
| ---- | ---------------------------------------------------------------- | ------------------------------------------------------------------ |
| 1.0  | `devbox.json`/`devbox.lock`: `go`, `kustomize` (done, `7ca769f`) | None (dev tooling only)                                            |
| 1    | ApplicationSets read URL/revision from `values`                  | None: Git defaults equal the old literals; zero-diff vs master     |
| 2    | Terraform sets `root` source + patches; `argocd_code_revision`   | In-place update of `root` only (same URL, `HEAD`); 0 destroy       |
| 3    | Annotation keys `homelab/gitops-toggle`, `homelab/source-kind`   | Applications get new annotation keys on next sync; no other effect |
| 4    | `pocketid_immich_callback_urls` / `dotfiles_repo_url` defaults   | None if `homelab-infra` already sets both (owner gate)             |
| 5    | Spec, ADR-034, `docs/agents/argocd.md`                           | None                                                               |
| 6    | k3d live verification                                            | None (local cluster)                                               |

### What does not change

- Application names and namespaces (re-point, not recreate): no resource is destroyed or recreated.
- `values_repo_url`, `values_revision`, the `$code` ref, overlay generator and open profile enum (Phase 5, #121).
- `examples/*/variables.tf` (AGENTS.md: no new `variable` under `examples/`).
- Plain `kubectl apply -f argocd/root-app.yaml` still works: the Git defaults satisfy `missingkey=error`; it just drops
  the Terraform patches (documented in ADR-035 and `docs/agents/argocd.md`).

### Verification layers (cheapest first)

1. Offline: `check-homepage-appset.sh` renders `templatePatch` with sample values (URL, revision, no-`.git`, ssh form);
   `check-features-overlays.sh` proves zero diff vs `origin/master`; `check-argocd-code-repo.sh` asserts patch paths,
   Git defaults and Terraform references agree; `terraform validate` and `check-terraform-module.sh`.
2. Early k3d (Task 2, Step 5): the patches apply in a real Argo CD kustomize build.
3. Full k3d (Task 6): branch revision flows to every code-repo source, empty revision renders `HEAD`, plain
   `kubectl apply` of `root-app.yaml` produces no `missingkey` error.
4. Owner prod checklist (hand-off): `terraform plan` on `homelab-infra` shows only an in-place `root` update.

## Decisions that deviate from or narrow the spec

- **No Helm chart for `argocd/bootstrap`** (owner choice 2026-11-20): spec Design 3 is replaced by the ADR-035 mechanism
  above. Update the spec in Task 5.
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
- Required before "done" (AGENTS.md): live k3d verify, Task 6. If Docker/k3d is unavailable, stop and say so.
- Do not commit secrets or decrypted files.

## Review Focus

1. `argocd_code_revision` empty or unset must render `HEAD`, never an empty `targetRevision` (test in Task 2).
2. A hermes-roster list element or a generator missing the new keys fails every Application with `missingkey=error`
   (asserted in Tasks 1 and 2).
3. A URL without `.git`, or an `ssh://` URL, must pass through verbatim (render test in Task 1).
4. Removing a Terraform default changes the owner plan unless `homelab-infra` already sets the value: owner gate in
   Task 4.
5. The zero-diff proofs in `check-features-overlays.sh` compare against `origin/master`; an un-normalized
   `templatePatch` edit fails CI (Tasks 1 and 3).

## File structure

| File                                                                        | Responsibility                                               |
| --------------------------------------------------------------------------- | ------------------------------------------------------------ |
| `argocd/bootstrap/applicationset.yaml`, `hermes-roster-applicationset.yaml` | New generator `values` keys; `templatePatch` uses them       |
| `terraform/argocd.tf`, `terraform/variables.tf`                             | Root app override, generator patches, `argocd_code_revision` |
| `scripts/check-argocd-code-repo.sh` (new)                                   | Asserts patch paths and Git defaults agree                   |
| `scripts/check-homepage-appset.sh`, `scripts/check-features-overlays.sh`    | Extended for the new keys / normalization                    |

---

### Task 1: ApplicationSets read the code repo URL and revision from values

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
- Task 2 consumes these exact key names.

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
      `repoURL:` lines (Terraform patches them, Task 2). Update the header comment of `applicationset.yaml` to list the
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

### Task 2: Terraform supplies the code repo URL and revision

**Files:**

- Modify: `terraform/argocd.tf` (`argocd_root_kustomize_patches`, `argocd_root_app`), `terraform/variables.tf`
- Create: `scripts/check-argocd-code-repo.sh`; wire into `.github/workflows/homepage-checks.yaml` paths and steps

**Interfaces:**

- Consumes: Task 1 key names.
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
      build, so check it now, not in Task 6. `just k3d-up` → `eval "$(just k3d-env)"` →
      `terraform -chdir=examples/complete init && apply` (literals only in `main.tf`, no new `variable`). Expected:
      `kubectl -n argocd get applicationset homelab hermes-roster -o jsonpath='{..codeRepoUrl}'` prints the URL, and
      `kubectl -n argocd get app root -o jsonpath='{.status.conditions}'` has no `ComparisonError`/kustomize error. If
      Docker/k3d is unavailable, stop and say so.
- [ ] **Step 6: Commit** `feat(terraform): argocd_code_revision and code repo URL for root and ApplicationSets`.

---

### Task 3: Drop the owner prefix from Application annotation keys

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

### Task 4: Remove owner defaults from the Terraform module (owner gate)

**Files:**

- Modify: `terraform/variables.tf` (`pocketid_immich_callback_urls` default; `cursor_self_hosted_agents_config` default
  `dotfiles_repo_url`), `terraform/modules/cursor-self-hosted-agents/variables.tf`, `.../start.sh`,
  `.../tests/replicas.tftest.hcl`

**Interfaces:**

- `pocketid_immich_callback_urls` default becomes `[]`. `dotfiles_repo_url` default becomes `""`; an empty value means
  skip dotfiles in `start.sh` (guard with `[ -n "$DOTFILES_URL" ]`; read the script first). `examples/*/main.tf` keep
  their literals.

- [ ] **Step 1: OWNER GATE.** Do not merge until `homelab-infra` sets both inputs explicitly and its `terraform plan`
      shows no diff for them. Record the confirmation in the PR body.
- [ ] **Step 2: Add `terraform test` assertions** in the cursor module tests: `dotfiles_repo_url = ""` plans without
      error and yields no dotfiles env.
- [ ] **Step 3: Run `terraform -chdir=terraform/modules/cursor-self-hosted-agents test`; expected FAIL, then implement,
      then PASS.**
- [ ] **Step 4: Commit** `refactor(terraform): remove owner-specific defaults from module inputs`.

---

### Task 5: Update the docs

**Files:**

- Modify: `docs/superpowers/specs/2026-11-20-public-homelab-repo-design.md`,
  `docs/decisions/ADR-034-public-homelab-repo.md`, `docs/agents/argocd.md`

- [ ] **Step 1: Docs.** Spec Design 3: replace "becomes a small Helm chart" with the ADR-035 mechanism and the Phase
      2/Phase 5 split above; drop the owner-identifier guard from the spec's Phase 2 scope (not implemented here).
      ADR-034 Phase 2 row: record the outcome (code repo URL/revision parameterized, module defaults removed, annotation
      prefix dropped). `docs/agents/argocd.md`: document `argocd_github_repo_url`, `argocd_code_revision`, and that
      plain `kubectl apply` of `root-app.yaml` drops the patches (as ADR-035 already says).
- [ ] **Step 2: Commit** `docs(adr): record phase 2 outcome`.

---

### Task 6: Live verification (required before done)

No new files. This is the AGENTS.md "required live k3d verify": everything runs through `examples/complete/` (local
state, k3d), never `terraform/` directly. Record commands and outcomes in the PR body (no secrets, OTP or age keys).

- [ ] **Step 0: Preconditions.** (a) Docker daemon up (`docker info`). (b) Age key available (`SOPS_AGE_KEY` or
      `~/.config/sops/age/keys.txt`) so `secrets.enc.yaml` decrypts. (c) The branch under test is **pushed to origin**
      (Step 3 points Argo CD at it) and Argo CD can read the repo (`argocd.github_token` in `secrets.enc.yaml`; a
      private repo may otherwise need a git mirror, AGENTS.md). (d) Both `KUBECONFIG` and `KUBE_CONFIG_PATH` set by
      `eval "$(just k3d-env)"` (the Argo CD provider reads `KUBECONFIG`). (e) Reuse check: `k3d cluster list` and
      `examples/complete/terraform.tfstate` may already exist from an earlier run; an existing `homelab-sandbox` cluster
      is reused, so Step 2 is an incremental apply, not a fresh one. If Docker/k3d is unavailable, **stop and say so**.
- [ ] **Step 1:** `just k3d-up` → `eval "$(just k3d-env)"` → `kubectl get nodes` shows `Ready`.
- [ ] **Step 2:** `devbox run -- terraform -chdir=examples/complete init && plan && apply` (or `just provision`). The
      wrapper already has `argocd_root_app_enabled` (default `true`) and `argocd_features_profile = "k3d"`, so `root` is
      created with the k3d profile path. Expected: plan shows an in-place update of `root` only (or a create on a fresh
      cluster), 0 destroy;
      `kubectl -n argocd get app root -o jsonpath='{.spec.source.repoURL} {.spec.source.targetRevision}'` prints the URL
      above and `HEAD`; `kubectl -n argocd get app root -o jsonpath='{.spec.source.kustomize.patches}'` contains the
      `codeRepoUrl` / `codeRevision` patches.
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
- [ ] **Step 7: Clean up and record.** `git diff --exit-code examples/` must be empty (all temporary `main.tf` edits
      reverted; if any were applied, run one more `apply` so cluster state matches the reverted file); `root-plain` is
      gone; leave the k3d cluster running (`just destroy` only if the owner asks). Paste into the PR body: the commands
      of Steps 2-6 and their outcomes, the Step 3 jsonpath output, and the final `kubectl -n argocd get applications`.
- [ ] **Step 8: Owner prod checklist (hand-off, not run here).** In `homelab-infra`: `terraform plan` shows only an
      in-place update of `root` (added patches, same URL, `HEAD`), 0 destroy; after apply,
      `kubectl -n argocd get app root -o yaml` matches; all apps stay `Synced`.
