# Design: `terraform/` as a backend-free, secret-free reusable module (#124)

- **Date:** 2026-11-20
- **Status:** approved (owner, 2026-11-20)
- **Related:** #124, #121 (Phase 5), ADR-034, commit `2acfeb9`
- **Size:** small change (mechanical removals, docs, one guard script)

## Intent

Other repositories (the private `vymarkov/homelab-infra`) consume `terraform/`
as a module. A module must not declare a backend and must not carry one
deployment's secrets. Commit `2acfeb9` removed `terraform/backend.tf`. This
change finishes the job: it removes the prod tfvars (now moved to the private
repo), the example backend stubs that only existed to dodge the old `pg`
backend, and every doc and script that still treats `terraform/` as a root.

## Goals

- `terraform/` contains no `backend` block and no encrypted prod tfvars.
- Nothing in the repo tells people to run `init/plan/apply` inside `terraform/`.
- A guard stops a backend (or a "run it directly" instruction) coming back.
- `examples/*` keep working with local state, unchanged.

## Non-goals

- Moving the `provider` blocks out of `terraform/providers.tf`. A module that
  configures its own providers cannot be used with `count`, `for_each` or
  `depends_on`. That is a separate, larger follow-up (option C); this change
  only documents the limitation in `terraform/NOTES.md`.
- `examples/complete/secrets.enc.yaml`, `.env.enc`, `argocd/**/*.enc.yaml`
  (other issues, #119 and the "move owner-only roots" issue).
- Editing historical ADRs and plans under `docs/decisions/` and
  `docs/superpowers/`.

## Anti-goals

- Silent local state: `terraform -chdir=terraform apply` must not become a
  quiet way to apply prod without remote state.
- Losing the only copy of prod config. The owner confirmed it already lives in
  the private repo; the plan still records that as a precondition.

## Approaches

1. **Docs and tooling only.** Smallest, but nothing prevents regression.
2. **Docs and tooling plus a guard (chosen).** Same cleanup plus a check that
   `terraform/` has no `backend` block.
3. **Full module conversion** (providers move to roots). Delivers the goal
   completely but is project-sized and needs live k3d and DR verification.
   Split into a follow-up issue.

Chosen: 2, because #124 is scoped to the backend, and 3 needs its own design.

## Changes

1. **Delete** `terraform/terraform.enc.tfvars`, `scripts/decrypt_secrets.sh`,
   `scripts/encrypt_secrets.sh` (no callers in `justfile`, CI, `devbox.json`
   or `package.json`; no DR `.enc.tfvars` exists). Scripts are removed, not
   stubbed (builder's call).
2. **Delete** `examples/{complete,disaster-recovery,onepassword}/backend.tf`.
   Each is `backend "local" { path = "terraform.tfstate" }`, which is
   Terraform's default, so behaviour is unchanged and existing
   `terraform.tfstate` files stay valid.
3. **Config cleanup:** drop `!terraform/*.enc.tfvars` and
   `!examples/disaster-recovery/*.enc.tfvars` from `.gitignore`; drop the
   `terraform/terraform.tfvars` and `examples/disaster-recovery/terraform.tfvars`
   rules from `.sops.yaml`; adjust `.github/workflows/sops-config.yaml`, which
   exercises those rules, so it still passes.
4. **Docs and scripts:** `.env.example` (drop `PG_CONN_STR` or mark it as a
   consumer-root setting), `.devcontainer/post-create.sh`,
   `.devcontainer/README.md`, `.github/copilot-instructions.md` (including the
   stale `TF_DR_PG_CONN_STR` line, to be verified), `AGENTS.md` (secrets
   section, env setup, `fmt` note, line about the production Neon `pg`
   backend), `docs/sops-age-secrets.md`, `docs/sops-age-key-bootstrap.md`,
   `docs/backstage-coder-token.md`, `docs/coder-platform.md`,
   `docs/oidc-pocket-id.md`, `examples/complete/README.md`,
   `examples/disaster-recovery/README.md`, and variable descriptions in
   `terraform/*.tf` that say "in terraform.enc.tfvars". Point readers to the
   private repo for prod values.
5. **DR isolation test:** in `examples/disaster-recovery/tests/isolation.sh`
   replace "backend.tf must exist with `backend "local"`" by "DR example
   declares no `backend` block" (state stays local by default).
6. **Guard:** new `scripts/check-terraform-module.sh` plus a CI step. It fails
   if `terraform/*.tf` contains a `backend` block, or if live docs and scripts
   (excluding `docs/decisions/` and `docs/superpowers/`) instruct
   `terraform -chdir=terraform init|plan|apply`. `validate` and `fmt` are
   allowed.
7. **Notes:** `terraform/NOTES.md` links the follow-up issue about provider
   blocks. The issue itself is created only if the owner asks.

## Constraints

- Run Terraform only inside `devbox shell` / `devbox run --`.
- `AGENTS.md` requires live verification for `terraform/` changes. No
  functional change to `terraform/` is made, so verification is narrowed to
  the checks below; a full k3d bring-up only if the owner wants it.

## Verification

- `terraform -chdir=examples/complete init` then `plan`: state is picked up,
  no resources are lost or recreated by the backend change. This also settles
  whether Terraform asks for a re-`init` or `-migrate-state` after an explicit
  local backend is removed.
- Same `init -backend=false` plus `validate` for `examples/disaster-recovery`
  and `examples/onepassword`.
- `bash examples/disaster-recovery/tests/isolation.sh` passes.
- `scripts/check-terraform-module.sh` passes on the branch and fails on a
  deliberately re-added `backend` block.
- `.github/workflows/sops-config.yaml` logic still passes locally.

## Risks

- Removing the file from the branch does not remove it from git history.
  Encrypted values stay readable by anyone holding the age key. If that key
  has ever leaked, rotate. Out of scope here.
- The guard's doc-grep can false-positive; it is limited to live files for
  that reason.

## Left to the builder

Exact wording of doc edits, the guard's file list and regexes, and the
`sops-config.yaml` adjustment. The builder confirms, before deleting
`terraform.enc.tfvars`, that the owner's private repo holds the prod values.
