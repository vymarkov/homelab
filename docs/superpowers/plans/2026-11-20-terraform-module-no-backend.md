# Backend-free `terraform/` module (#124) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Finish #124: `terraform/` is a reusable module with no backend and no prod tfvars, and nothing in the repo treats it as a root.

**Architecture:** Delete the example backend stubs and the prod encrypted tfvars (already moved to the private repo), clean docs and config that reference them, and add a small bash guard (with its own fixture test) plus a CI workflow so a backend or "run it directly" instruction cannot return.

**Tech Stack:** bash, Terraform (via `devbox run --`), SOPS config, GitHub Actions.

**Spec:** `docs/superpowers/specs/2026-11-20-terraform-module-no-backend-design.md`

## Global Constraints

- Run Terraform only inside `devbox shell` or `devbox run --` (AGENTS.md).
- Do not edit `docs/decisions/**` or `docs/superpowers/**` (historical), except the new plan and spec.
- Do not add a `variable` block under `examples/` (AGENTS.md).
- Do not commit decrypted secrets; never print values from the old `terraform.enc.tfvars`.
- Do not touch `terraform/providers.tf` (provider blocks are a follow-up, out of scope).
- Commit messages follow conventional commits; branch is `feat/124-remove-terraform-backend`.

## Review Focus

- A commented-out `# backend "pg" {}` in `terraform/*.tf` must not trip the guard (Task 1 test).
- `terraform -chdir=terraform validate` and `fmt` in docs must pass the guard; `init|plan|apply` must fail it (Task 1 test).
- Old commands inside `docs/decisions/` and `docs/superpowers/` must not fail the guard (Task 1 test).
- Removing explicit `backend "local"` must not lose the existing `examples/complete` state (Task 2 verification).
- After removing two `.sops.yaml` rules, the `sops-config` workflow must not reference them (Task 3).
- No remaining reference to the deleted scripts or `terraform.enc.tfvars` in live files (Task 3 and 5 greps).

---

### Task 1: Guard script, its test, and CI

**Files:**
- Create: `scripts/check-terraform-module.sh`
- Create: `scripts/test-check-terraform-module.sh`
- Create: `.github/workflows/terraform-module.yaml`

**Interfaces:**
- Produces: `scripts/check-terraform-module.sh [ROOT]`. `ROOT` defaults to the repo root (`$(git rev-parse --show-toplevel)`). Exit 0 when clean; exit 1 and print each offending `file:line` to stderr otherwise.
- Rule A: any non-comment line in `ROOT/terraform/*.tf` matching `^[[:space:]]*backend[[:space:]]+"` fails.
- Rule B: any line in live files under `ROOT` matching `terraform -chdir=terraform (init|plan|apply)` or `cd terraform && terraform (init|plan|apply)` fails. Live files: `*.md`, `*.sh`, `*.yml`, `*.yaml`, `justfile`. Excluded paths: `.git`, `node_modules`, `.terraform`, `.worktrees`, `.devbox`, `docs/decisions`, `docs/superpowers`, `CHANGELOG.md`, and the two `check-terraform-module` scripts themselves.

- [ ] **Step 1: Write the failing test `scripts/test-check-terraform-module.sh`.** It builds fixture trees in `mktemp -d` and runs the guard against each with `bash scripts/check-terraform-module.sh "$tmp"`. Cases (name, fixture, expected exit):
  - `clean`: `terraform/main.tf` with `resource` only, `README.md` with `terraform -chdir=terraform validate` and `terraform -chdir=terraform fmt` → 0
  - `backend_block`: `terraform/backend.tf` with `terraform { backend "pg" {} }` → 1
  - `commented_backend`: `terraform/main.tf` containing `# backend "pg" {}` → 0
  - `doc_plan`: `README.md` containing `terraform -chdir=terraform plan` → 1
  - `doc_cd_init`: `x.sh` containing `cd terraform && terraform init` → 1
  - `historical_doc`: `docs/decisions/ADR-1.md` containing `terraform -chdir=terraform apply` → 0

  The script prints `ok: <name>` / `FAIL: <name>` and exits non-zero if any case failed. Use `set -euo pipefail`; the guard call must be wrapped so a non-zero exit is captured, not fatal.

- [ ] **Step 2: Run it to verify it fails.** Run: `bash scripts/test-check-terraform-module.sh`. Expected: fails because `scripts/check-terraform-module.sh` does not exist.

- [ ] **Step 3: Implement `scripts/check-terraform-module.sh`** with the interface above. Use `grep -rEn` with `--exclude-dir` and `--include` for Rule B and a `grep -vE '^\s*#'`-style filter for Rule A (strip leading-comment lines before matching).

- [ ] **Step 4: Run the test.** Run: `bash scripts/test-check-terraform-module.sh`. Expected: six `ok:` lines, exit 0.

- [ ] **Step 5: Run the guard on the real repo to confirm it is red for the right reasons.** Run: `bash scripts/check-terraform-module.sh`. Expected: exit 1, listing at least `.github/copilot-instructions.md`, `.devcontainer/post-create.sh` and `.devcontainer/README.md`. No hit may come from `docs/decisions/` or `docs/superpowers/`. These are fixed in Task 4.

- [ ] **Step 6: Add `.github/workflows/terraform-module.yaml`.** Triggers `pull_request` and `push` to `master`, `permissions: contents: read`, one job on `ubuntu-latest` with `actions/checkout@v7`, running the test script and then the guard. No path filter (it is a cheap grep).

- [ ] **Step 7: Commit** (the guard is red on the real repo until Task 4, which is expected; the workflow only matters once merged).

```bash
git add scripts/check-terraform-module.sh scripts/test-check-terraform-module.sh .github/workflows/terraform-module.yaml
git commit -m "ci(terraform): guard terraform/ against backend blocks and direct-run docs (#124)"
```

### Task 2: Remove example backend stubs

**Files:**
- Delete: `examples/complete/backend.tf`, `examples/disaster-recovery/backend.tf`, `examples/onepassword/backend.tf`
- Modify: `examples/disaster-recovery/tests/isolation.sh:31-34`
- Modify: `examples/disaster-recovery/README.md:12`
- Modify: `examples/complete/README.md:13`

**Interfaces:**
- Consumes: nothing.
- Produces: `isolation.sh` asserts the DR example declares no `backend` block.

- [ ] **Step 1: Update `isolation.sh` first (failing check).** Replace the two checks at lines 31–34 with one: fail with `"examples/disaster-recovery must not declare a backend (state is local by default)"` if `grep -Eq '^[[:space:]]*backend[[:space:]]+"' "$dr"/*.tf`. Run `bash examples/disaster-recovery/tests/isolation.sh`. Expected: FAIL on that message, because `backend.tf` still exists.

- [ ] **Step 2: Delete the three `backend.tf` files** with `git rm`.

- [ ] **Step 3: Snapshot the live state, then re-init.** Run `cp examples/complete/terraform.tfstate "$CLAUDE_JOB_DIR/tmp/complete.tfstate.before"`, then `devbox run -- terraform -chdir=examples/complete init`. Expected: init succeeds (it may report the local backend was unconfigured; if it asks for `-migrate-state` or `-reconfigure`, use the one it names and record which). Then `devbox run -- terraform -chdir=examples/complete state list | wc -l` must equal the count from the snapshot (`terraform state list -state="$CLAUDE_JOB_DIR/tmp/complete.tfstate.before" | wc -l`).

- [ ] **Step 4: Plan check.** If the k3d cluster is up (`eval "$(just k3d-env)"` and `kubectl get nodes` Ready), run `devbox run -- terraform -chdir=examples/complete plan` and expect no resource to be destroyed because of the backend change. If k3d is not up, run `terraform -chdir=examples/complete validate` and note in the PR that `plan` was not run.

- [ ] **Step 5: Validate the other two examples.** Run `devbox run -- terraform -chdir=examples/disaster-recovery init -backend=false` then `validate`, and the same for `examples/onepassword`. Expected: `Success! The configuration is valid.`

- [ ] **Step 6: Fix READMEs.** In `examples/disaster-recovery/README.md:12` remove `backend.tf +` from the file-table row (state is local by default). In `examples/complete/README.md:13` replace the sentence about the Neon `pg` backend with: `terraform/` is a backend-free module; this root keeps local state.

- [ ] **Step 7: Run `bash examples/disaster-recovery/tests/isolation.sh`.** Expected: passes.

- [ ] **Step 8: Commit.**

```bash
git add -A examples
git commit -m "refactor(examples): drop redundant local backend stubs (#124)"
```

### Task 3: Remove prod tfvars, scripts, and config rules

**Files:**
- Delete: `terraform/terraform.enc.tfvars`, `scripts/decrypt_secrets.sh`, `scripts/encrypt_secrets.sh`
- Modify: `.gitignore:32-33`, `.sops.yaml`, `.github/workflows/sops-config.yaml`

**Interfaces:**
- Consumes: owner's confirmation (given 2026-11-20) that prod values live in `vymarkov/homelab-infra`.
- Produces: `.sops.yaml` keeps rules for `examples/complete/secrets\.enc\.yaml$`, `argocd/.+\.enc\.yaml$` and `\.env$` only.

- [ ] **Step 1: Re-check callers.** Run `grep -rnI 'decrypt_secrets\|encrypt_secrets' justfile .github/workflows devbox.json package.json scripts`. Expected: no hits outside the two scripts themselves. If any appear, stop and report.

- [ ] **Step 2: `git rm` the three files.**

- [ ] **Step 3: `.gitignore`.** Remove the `# Encrypted tfvars files` comment and its two `!…enc.tfvars` lines (keep the `*.tfvars` ignore).

- [ ] **Step 4: `.sops.yaml`.** Remove the `examples/disaster-recovery/terraform.tfvars` and `terraform/terraform.tfvars` rules.

- [ ] **Step 5: `sops-config.yaml`.** In the smoke step remove the `terraform` and `examples/disaster-recovery` fixture dirs, their two `printf` lines, and those two paths from the `for` loop; keep `examples/complete/secrets.enc.yaml`, `argocd/test.enc.yaml`, `test.env`. Update the `mkdir -p` accordingly.

- [ ] **Step 6: Verify the workflow logic locally.** With `sops` from devbox, reproduce the step in a temp dir against the edited `.sops.yaml`. Expected: three `ok:` lines. Check that `sops-config.yaml` has no remaining reference to a removed rule.

- [ ] **Step 7: Commit.**

```bash
git add -A .gitignore .sops.yaml .github/workflows/sops-config.yaml scripts terraform/terraform.enc.tfvars
git commit -m "chore: remove prod terraform.enc.tfvars and secret scripts, moved to private repo (#124)"
```

### Task 4: Docs and script cleanup

**Files:**
- Modify: `.env.example`, `.devcontainer/post-create.sh`, `.devcontainer/README.md`, `.github/copilot-instructions.md`, `AGENTS.md`, `docs/sops-age-secrets.md`, `docs/sops-age-key-bootstrap.md`, `docs/backstage-coder-token.md`, `docs/coder-platform.md`, `docs/oidc-pocket-id.md`, `terraform/NOTES.md`, and variable descriptions in `terraform/*.tf`

**Interfaces:**
- Consumes: guard from Task 1 as the acceptance check.
- Produces: wording rule used everywhere: "Prod values live in the private `homelab-infra` repo; `terraform/` is a module consumed by a root."

- [ ] **Step 1: `.env.example`.** Delete the `PG_CONN_STR` block (comment lines and `PG_CONN_STR=`).

- [ ] **Step 2: `.devcontainer/post-create.sh`.** Remove the `decrypt_secrets.sh` branch (the `SOPS_AGE_KEY` block that only echoes) and change the "Next steps" lines so they no longer mention `PG_CONN_STR` or `cd terraform && terraform init`; point to `examples/complete/` and `docs/k3d-dev-cluster.md`.

- [ ] **Step 3: `.devcontainer/README.md`.** Remove the `PG_CONN_STR` bullet (≈line 69), rewrite the "Initialize Terraform" block (≈lines 74–79) to use a consuming root (`terraform -chdir=examples/complete init`), rewrite the "Secrets Management" section (≈lines 127–141) so it no longer references the deleted scripts or `.enc.tfvars`, and delete the "Terraform init fails" PG tips (≈lines 207–210).

- [ ] **Step 4: `.github/copilot-instructions.md`.** Replace lines 14–16 and 23 (`terraform -chdir=terraform init|plan|apply`) with the consuming-root form; keep `validate` and `fmt`, and drop the `enc.tfvars` fmt note (lines 21–22). Update the Secrets lines (≈27, 46) to remove the scripts and `terraform.enc.tfvars`. Check line 64's `TF_DR_PG_CONN_STR` against `.github/workflows/dr-test.yaml`; remove it from the list if the workflow does not use it.

- [ ] **Step 5: `AGENTS.md`.** Fix: Environment setup step 3 (the decrypt step, ≈lines 71–75) removed or replaced with a pointer to the private repo; Secrets section line ≈82 (`terraform.enc.tfvars` as the source of tfvars) rewritten; line ≈107 ("offline `terraform.enc.tfvars`" exception) reworded to "offline encrypted tfvars in the private deployment repo"; the `terraform -chdir=terraform fmt` note (≈line 147) deleted because the file is gone; line ≈309 drop "(production Neon `pg` backend)" and say `terraform/` is a module.

- [ ] **Step 6: Docs.** In `docs/sops-age-secrets.md`, `docs/sops-age-key-bootstrap.md`, `docs/backstage-coder-token.md`, `docs/coder-platform.md`, `docs/oidc-pocket-id.md`: replace each `sops terraform/terraform.enc.tfvars`, `./scripts/decrypt_secrets.sh` and "encrypted tfvars" instruction with the private-repo wording, keeping the surrounding procedure intact. Find the lines with `grep -nE 'enc\.tfvars|decrypt_secrets|encrypt_secrets' <file>`.

- [ ] **Step 7: `terraform/*.tf` descriptions.** In `terraform/gha-runners.tf`, `terraform/variables.tf` and the `argocd.tf` comment, change "in terraform.enc.tfvars" to "in the deployment's tfvars (private repo)". Description-only edits; no resource changes. Run `devbox run -- terraform fmt terraform/gha-runners.tf terraform/variables.tf terraform/argocd.tf`.

- [ ] **Step 8: `terraform/NOTES.md`.** Keep the existing first bullet, drop the `.env.example` pointer (it no longer has `PG_CONN_STR`), and add a bullet: this module still declares provider blocks in `providers.tf`, so a consumer cannot use `count`, `for_each` or `depends_on` on it; moving them to the roots is a follow-up.

- [ ] **Step 9: Run the guard.** Run: `bash scripts/check-terraform-module.sh && bash scripts/test-check-terraform-module.sh`. Expected: both exit 0.

- [ ] **Step 10: Commit.**

```bash
git add -A
git commit -m "docs: treat terraform/ as a module, drop pg backend and prod tfvars references (#124)"
```

### Task 5: Final verification

**Files:** none (verification only).

- [ ] **Step 1: Leftover references.** Run `grep -rnI -e 'terraform.enc.tfvars' -e 'decrypt_secrets' -e 'encrypt_secrets' -e 'PG_CONN_STR' . --exclude-dir=.git --exclude-dir=node_modules --exclude-dir=.terraform --exclude-dir=.worktrees --exclude-dir=decisions --exclude-dir=superpowers`. Expected: only intentional hits (for example the NOTES.md bullet about consumer-side `PG_CONN_STR`, `examples/disaster-recovery/` isolation assertions that forbid it). Review each hit.

- [ ] **Step 2: Negative guard test.** Add `terraform { backend "pg" {} }` to a temp copy of `terraform/backend.tf`, run `bash scripts/check-terraform-module.sh`, confirm exit 1, then remove the temp file.

- [ ] **Step 3: Full checks.** Run `bash examples/disaster-recovery/tests/isolation.sh`, `devbox run -- terraform -chdir=terraform init -backend=false` and `validate`. Expected: all pass.

- [ ] **Step 4: Write the PR evidence.** Summarize commands and outcomes (including whether `plan` ran on `examples/complete`) for the PR description.

- [ ] **Step 5: Push and open the PR only if the owner asks.**
