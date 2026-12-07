# Fork-safe GitHub Actions workflows Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A fork with Actions enabled and no extra setup runs every workflow green or skipped; the owner pipeline is unchanged once four repository Variables are set.

**Architecture:** One runner switch `vars.RUNNER_LABEL` (fallback `ubuntu-24.04`) for image builds; `vars.ENABLE_*` flags skip jobs that need k3d, tailnet or the owner's age key; image paths derive from `github.repository_owner` / `github.repository`, lowercased. An offline guard script keeps owner literals out of `.github/workflows/`, and three check scripts stop asserting owner literals.

**Tech Stack:** GitHub Actions YAML, bash, yq (v4, mikefarah), actionlint.

**Spec:** `docs/superpowers/specs/2026-11-21-fork-safe-workflows-design.md`

## Global Constraints

- Variables (all strings): `RUNNER_LABEL` (owner value `gha-runners`), `ENABLE_DR_TEST`, `ENABLE_RUNNER_PROBE`, `ENABLE_VERDACCIO_NPM` (enabled when exactly `'true'`).
- Runner fallback is `ubuntu-24.04`; arm64 leg stays `ubuntu-24.04-arm`.
- Fork PRs into the owner's repo keep running on hosted runners (existing behaviour).
- GHCR paths must be lowercase.
- No owner literal (`vymarkov`) anywhere in `.github/workflows/` afterwards.
- Pinned action SHAs and tags stay untouched.
- Pushing `.github/workflows/**` needs a token with the `workflow` scope.
- Run tooling inside `devbox shell` / `devbox run --` (AGENTS.md).
- Reply/commit language: commits are conventional (`ci:`, `test:`, `docs:`), referencing `(#123)`.

## Review Focus

- Variables unset (a plain fork): every job runs on `ubuntu-24.04` or is skipped, none queues on `gha-runners` / `k3d-runner`. Guard test covers it (Task 1).
- Repo or owner with upper-case letters (`MyOrg/Homelab`): image tag is lowercased. Lowercase step is shared by all workflows and asserted by the guard (Task 2).
- Owner repo, `RUNNER_LABEL` unset by mistake: builds fall back to hosted, they do not fail. Expression test in Task 2.
- Fork PR into the owner repo: still hosted, no push, no login. Existing conditions must survive rewrite (Task 2).
- Fork that edits its repo URL / runner image: `homepage-checks` scripts stay green (Task 3).

---

### Task 1: Guard script `check-fork-safe-workflows.sh`

**Files:**
- Create: `scripts/check-fork-safe-workflows.sh`
- Create: `scripts/test-check-fork-safe-workflows.sh`
- Modify: `.github/workflows/terraform-module.yaml` (add the two scripts as steps, same style as the existing guard steps)

**Interfaces:**
- Produces: `bash scripts/check-fork-safe-workflows.sh [ROOT]` — `ROOT` defaults to the repo root; scans `ROOT/.github/workflows/*.y*ml`; exit 0 clean, exit 1 with one `check-fork-safe-workflows: <file>: <reason>` line per violation on stderr. Rules: (a) any `vymarkov` text fails; (b) a job whose `runs-on` contains the literal `gha-runners` fails; (c) a job whose `runs-on` contains the literal `k3d-runner` fails unless that job's `if` contains `vars.ENABLE_`.
- Consumes: nothing from other tasks. Tasks 2 and 3 make the real workflows pass it.

- [ ] **Step 1: Write the fixture test** in `scripts/test-check-fork-safe-workflows.sh`, modelled on `scripts/test-check-terraform-module.sh` (`run_case <name> <expected-exit> <workflow-yaml>` builds a temp `ROOT/.github/workflows/w.yml`). Cases: clean hosted job → 0; `runs-on: gha-runners` → 1; `runs-on: ${{ vars.RUNNER_LABEL || 'ubuntu-24.04' }}` → 0; `k3d-runner` without `if` → 1; `k3d-runner` with `if: vars.ENABLE_DR_TEST == 'true'` → 0; text `ghcr.io/vymarkov/x` in a comment → 1.
- [ ] **Step 2: Run it, expect FAIL** — `bash scripts/test-check-fork-safe-workflows.sh` fails because the guard does not exist.
- [ ] **Step 3: Implement the guard** with `yq` for rules (b)/(c) (`.jobs | to_entries[]`, `runs-on` as string via `tostring`) and `grep -rn vymarkov` for rule (a).
- [ ] **Step 4: Run the test, expect all cases `ok`.**
- [ ] **Step 5: Run the guard on the real repo, expect FAIL** listing the current violations (this is the work list for Tasks 2 and 3). Do not wire it into the workflow file yet if that would turn CI red before Task 3; add the workflow steps in Task 3's last step instead.
- [ ] **Step 6: Commit** `test(ci): guard workflows against owner literals and unguarded self-hosted labels (#123)`.

### Task 2: Image workflows — runner switch and owner-derived paths

**Files:**
- Modify: `.github/workflows/backstage-image.yml`, `build-verdaccio-image.yml`, `build-gha-runner-image.yml`, `devcontainer-prebuild.yml`, `devcontainer-build-and-push.yml`

**Interfaces:**
- Consumes: the Task 1 guard as the acceptance test.
- Produces: per workflow, a first step `Lowercase image owner` writing `owner` (from `${GITHUB_REPOSITORY_OWNER,,}`) and, for the two devcontainer workflows, `repo` (from `${GITHUB_REPOSITORY,,}`) to `$GITHUB_OUTPUT`; every `ghcr.io/vymarkov/<name>` becomes `ghcr.io/${{ steps.lc.outputs.owner }}/<name>`, and `ghcr.io/vymarkov/k8s-homelab/<name>` becomes `ghcr.io/${{ steps.lc.outputs.repo }}/<name>`. For `devcontainer-build-and-push`, `IMAGE_NAME` is dropped in favour of the `repo` output. Comments mentioning the owner path become `<owner>`.

- [ ] **Step 1: Confirm the red state:** `bash scripts/check-fork-safe-workflows.sh` lists these five files.
- [ ] **Step 2: Runner expressions.** Same-repo / non-PR jobs use `${{ vars.RUNNER_LABEL || 'ubuntu-24.04' }}`. Jobs that already fall back for fork PRs become `${{ (<existing same-repo condition>) && (vars.RUNNER_LABEL || 'ubuntu-24.04') || 'ubuntu-24.04' }}`. In `devcontainer-prebuild` the matrix `runner` for amd64 becomes `${{ vars.RUNNER_LABEL || 'ubuntu-24.04' }}` (via a job-level expression, since matrix values cannot read `vars`; the arm64 entry is unchanged) and `manifest` uses the plain variable expression.
- [ ] **Step 3: ARC-only steps.** In `devcontainer-prebuild`, steps conditioned on `matrix.runner == 'gha-runners'` / `!= 'gha-runners'` (Buildx host-network) switch to `startsWith(runner.name, 'gha-runners')`, matching the existing free-disk step.
- [ ] **Step 4: Lowercase step and path rewrite** as in the Interfaces block, including `imageName`, `cacheFrom`, `tags`, the smoke `docker run` in `build-gha-runner-image`, and the `devpod --repository` and metadata `images` in `devcontainer-build-and-push`.
- [ ] **Step 5: Verify.** `actionlint .github/workflows/*.yml` (via `devbox run -- actionlint`, or `go run github.com/rhysd/actionlint/cmd/actionlint@latest`) exits 0. `grep -rn vymarkov .github/workflows/` shows only the files Task 3 still owns. Evaluate the new `runs-on` expressions once by hand for the four cases: owner push with var set, owner push with var unset, fork push, fork PR into owner repo.
- [ ] **Step 6: Commit** `ci: derive image paths and runner label from repo context (#123)`.

### Task 3: Gate self-hosted-only workflows and wire the guard

**Files:**
- Modify: `.github/workflows/dr-test.yaml`, `runner-probe.yaml`, `verdaccio-npm.yml`, `terraform-module.yaml`

**Interfaces:**
- Consumes: Task 1 guard.
- Produces: job-level conditions `dr-test`: `vars.ENABLE_DR_TEST == 'true' && (github.event_name != 'pull_request' || github.event.pull_request.head.repo.full_name == github.repository)`; `runner-probe`: `vars.ENABLE_RUNNER_PROBE == 'true'` (replaces the repo-name literal); `verdaccio-npm`: `vars.ENABLE_VERDACCIO_NPM == 'true'`. Runner labels in these jobs stay as they are.

- [ ] **Step 1: Apply the three conditions**; update the header comments of each file to name the variable that enables it.
- [ ] **Step 2: Add the guard steps** `bash scripts/test-check-fork-safe-workflows.sh` and `bash scripts/check-fork-safe-workflows.sh` to `terraform-module.yaml` after the existing guard steps; rename the job-level comment to say it also guards workflows.
- [ ] **Step 3: Verify.** `bash scripts/check-fork-safe-workflows.sh` exits 0; `actionlint` exits 0.
- [ ] **Step 4: Commit** `ci: skip k3d, tailnet and age-key jobs unless their ENABLE_* variable is set (#123)`.

### Task 4: Check scripts without owner literals

**Files:**
- Modify: `scripts/check-gha-runners.sh:113`, `scripts/check-argocd-code-repo.sh:32`, `scripts/check-features-overlays.sh` (lines ≈564, 576, 607, 626)

**Interfaces:**
- Produces: same pass/fail semantics on the unchanged repo; no owner literal in these scripts.

- [ ] **Step 1: Baseline.** Run `./scripts/check-gha-runners.sh`, `./scripts/check-argocd-code-repo.sh` and `./scripts/check-features-overlays.sh --against origin/master`; all pass before the change.
- [ ] **Step 2: `check-gha-runners.sh`** — the pin pattern becomes `ghcr.io/*/actions-runner:*@sha256:*`.
- [ ] **Step 3: `check-argocd-code-repo.sh`** — the templatePatch literal check compares against the root-app URL (`$url`) instead of the hard-coded owner (`grep -qF "$url"` on the patch).
- [ ] **Step 4: `check-features-overlays.sh`** — the placeholder repo URL becomes the neutral `https://example.invalid/code.git` on both sides of the zero-diff mapping; the `ref: values` lookahead regex matches `https://[^\n]+\.git` instead of the owner URL; the annotation-key mapping uses neutral `example.invalid/gitops-toggle` / `example.invalid/source-kind` placeholders. All substitutions apply to both compared trees, so the comparison stays symmetric.
- [ ] **Step 5: Verify.** The three scripts pass again. Then a fork simulation: in a scratch copy, change the root-app repo URL and the runner image prefix to `example.com/fork`, confirm the scripts still pass, discard the copy.
- [ ] **Step 6: Commit** `ci: make homepage check scripts owner-neutral (#123)`.

### Task 5: Fork documentation and final verification

**Files:**
- Create: `docs/forking.md` (Variables table, defaults, `master` default-branch note, GHCR package visibility, `workflow`-scope note)
- Modify: `AGENTS.md` (one line pointing to `docs/forking.md` under GitHub Actions), `TODO.md` if an item exists for this.

**Interfaces:**
- Consumes: variable names and semantics from the Global Constraints.

- [ ] **Step 1: Write `docs/forking.md`:** table of the four Variables (name, owner value, effect when unset), the statement that unset means hosted runners and skipped k3d/tailnet jobs, the `git fetch origin master` limitation, and the owner checklist (set the four Variables in Settings → Secrets and variables → Actions → Variables before merging).
- [ ] **Step 2: Full local verification:** `bash scripts/test-check-fork-safe-workflows.sh && bash scripts/check-fork-safe-workflows.sh`, the three check scripts, `actionlint`, `bash scripts/test-check-terraform-module.sh`; all exit 0.
- [ ] **Step 3: Real-fork verification (manual, recorded in the PR):** fork to a scratch account, enable Actions with no Variables, push a trivial change under `.devcontainer/` and `backstage/`, and confirm: no job queues, image jobs run on hosted runners, `dr-test` / `runner-probe` / `verdaccio-npm` show as skipped, no 403. Record run URLs. This is CI-only, with no cluster change; request a written waiver of the k3d live check (AGENTS.md) and say so in the PR.
- [ ] **Step 4: Commit** `docs: how to fork and run the workflows (#123)`.
