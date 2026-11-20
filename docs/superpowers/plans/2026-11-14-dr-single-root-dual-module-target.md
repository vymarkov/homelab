# DR harness: one root, dual `module.k8s`, `-target` sequencing — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the two-workspace DR harness with one Terraform root declaring two `module "k8s"` instances (source + recovery) against hardcoded kubeconfig paths, sequenced with `terraform apply -target`.

**Architecture:** `examples/disaster-recovery/` gains aliased `kubernetes`/`helm` providers (`source`/`recovery`) with literal `config_path`; two `module "k8s_*"` blocks receive the aliases via `providers = {}`. A single local state replaces the `source`/`recovery` workspaces. Scripts/Just/CI are the only entry points and always pass `-target=module.k8s_<role>`.

**Tech Stack:** Terraform 1.15.0 (devbox), `kubernetes ~> 2.35`, `helm 3.1.1`, k3d, Just, GitHub Actions.

**Spec:** [docs/superpowers/specs/2026-11-14-dr-single-root-dual-module-target-design.md](../specs/2026-11-14-dr-single-root-dual-module-target-design.md)

## Global Constraints

- Runtime `terraform 1.15.0`; example `required_version = ">= 1.5.0"` (do not use 1.6+/1.7+/1.11+ features).
- Providers: `kubernetes ~> 2.35` and `helm 3.1.1` — must match `terraform/providers.tf` exactly.
- Backend: **local** (`terraform.tfstate`), **no workspaces** — every entry point forces `terraform workspace select default`.
- Hardcoded kubeconfig literals: `${path.module}/../../kubeconfig-k3d-dr-source` and `.../kubeconfig-k3d-dr-recovery`.
- Every `terraform apply`/`plan` in scripts/Just/CI carries `-target=module.k8s_<role>`; **no bare apply/destroy**.
- S3 **creds** pass via `TF_VAR_postgresql_backup_s3_*` env, never `-var=` on the CLI. Non-secret S3 values may stay `-var`.
- Root outputs referencing the module's sensitive `argocd_admin_password` must be `sensitive = true`.
- DR is offline: no Tailscale/OIDC; do not touch `terraform/` module internals or prod.
- Do not add new `variable` blocks under `examples/` (AGENTS.md) — this plan only removes variables.

## Review Focus

Inputs/conditions the spec implies but no unit test exercises; each is pinned to a task below.

1. **Stale workspace selector** — `.terraform/environment` left as `source`/`recovery` silently redirects state to `terraform.tfstate.d/<ws>/`. → Task 2/3 assert `workspace select default`.
2. **Missing kubeconfig during an untargeted plan** — must not break `-target` plans. → Task 4 CI guard.
3. **Root output for an un-applied module** — `terraform output -raw <other>` errors until applied. → Task 1/2 role-scoped reads.
4. **Sensitive output without `sensitive = true`** — `validate` passes, `plan` fails. → Task 1 marks sensitive; Task 4 plan guard.
5. **Concurrent local applies** — single unlocked local state can corrupt. → Task 5 README single-operator note.
6. **Bucket-override mismatch** — recovery must not hardcode `s3://cnpg`; it falls back to the shared backup destination. → Task 1 wiring + isolation assert.

## Verification

Three tiers, run in order. Every task ends by running the **static** tier; Task 6 runs the **live** tier.

**Static (offline — every task):**

```bash
terraform -chdir=examples/disaster-recovery fmt -check
terraform -chdir=examples/disaster-recovery init -input=false
terraform -chdir=examples/disaster-recovery workspace select default
terraform -chdir=examples/disaster-recovery validate
just --justfile examples/disaster-recovery/justfile test-isolation
```

`validate` is necessary but **not** sufficient: it passes for a non-sensitive root output referencing a sensitive one, and it does not exercise lazy provider config. The shell isolation assertions and the targeted plan below cover those.

**Targeted plan (offline, needs the source kubeconfig only — run after Task 2):**

```bash
# recovery kubeconfig intentionally absent:
test ! -f kubeconfig-k3d-dr-recovery
terraform -chdir=examples/disaster-recovery plan -target=module.k8s_source
```

Expected: plan succeeds and never configures `kubernetes.recovery`/`helm.recovery` (the lazy-provider behavior the flow depends on). This is the local mirror of the CI guard added in Task 4.

**Live (required before calling implement done — Task 6):** clean leftover DR clusters/Garage/state first (Task 6 Step 1), then:

```bash
just --justfile examples/disaster-recovery/justfile ci-e2e
```

Expected: source and recovery clusters provision, the backup completes, and `restore-check` reports `restore_match=yes` with the source untouched.

## File Structure

| File | Responsibility |
| --- | --- |
| `examples/disaster-recovery/providers.tf` | `sops` + aliased `kubernetes`/`helm` providers (hardcoded `config_path`) |
| `examples/disaster-recovery/main.tf` | Two `module "k8s_source"` / `"k8s_recovery"` blocks + shared secrets |
| `examples/disaster-recovery/outputs.tf` | Two sensitive per-cluster Argo CD admin passwords |
| `examples/disaster-recovery/variables.tf` | Remove `env`, `mailpit_enabled`, `postgresql_restore_*` |
| `examples/disaster-recovery/mailpit.tf` | **Delete** |
| `examples/disaster-recovery/scripts/provision.sh` | Targeted staged applies per role; default workspace; `TF_VAR` creds |
| `examples/disaster-recovery/justfile` | `destroy` runs `plan -destroy`; `test-isolation` selects default |
| `examples/disaster-recovery/tests/isolation.sh` | Static assertions for the new structure (updated per task) |
| `examples/disaster-recovery/README.md` | New flow, state migration, single-operator note |
| `.github/workflows/dr-test.yaml` | Fixed names, global concurrency, cleanup, lazy-provider guard |

---

### Task 1: Terraform root — aliased providers, dual modules, outputs, variables

**Files:**
- Modify: `examples/disaster-recovery/providers.tf`
- Modify: `examples/disaster-recovery/main.tf`
- Modify: `examples/disaster-recovery/outputs.tf`
- Modify: `examples/disaster-recovery/variables.tf`
- Delete: `examples/disaster-recovery/mailpit.tf`
- Modify: `examples/disaster-recovery/tests/isolation.sh` (structure assertions only)

**Interfaces:**
- Produces: module instances `module.k8s_source`, `module.k8s_recovery`; provider aliases `kubernetes.source`/`kubernetes.recovery`/`helm.source`/`helm.recovery`; root outputs `argocd_admin_password_source`, `argocd_admin_password_recovery` (both sensitive).

- [ ] **Step 1: Replace the main.tf structure assertions in `tests/isolation.sh` (make them fail)**

Remove the assertions on `locals.dr` / `check "dr_workspace"` / workspace maps / `postgresql_restore_from_object_store = true` in `main.tf`. Add:

```bash
grep -Fq 'module "k8s_source"' "$main_tf" || fail "main.tf must declare module k8s_source"
grep -Fq 'module "k8s_recovery"' "$main_tf" || fail "main.tf must declare module k8s_recovery"
grep -Fq 'config_path' "$dr/providers.tf" || fail "providers.tf must set config_path"
grep -Eq 'alias[[:space:]]*=[[:space:]]*"source"' "$dr/providers.tf" || fail "providers.tf must alias source"
grep -Eq 'alias[[:space:]]*=[[:space:]]*"recovery"' "$dr/providers.tf" || fail "providers.tf must alias recovery"
grep -Fq 'kubeconfig-k3d-dr-source' "$dr/providers.tf" || fail "hardcoded source kubeconfig path missing"
grep -Fq 'kubeconfig-k3d-dr-recovery' "$dr/providers.tf" || fail "hardcoded recovery kubeconfig path missing"
if grep -q 'terraform.workspace' "$main_tf"; then fail "main.tf must not reference terraform.workspace"; fi
if grep -q 's3://cnpg' "$main_tf"; then fail "main.tf must not hardcode the bucket; rely on the shared destination path"; fi
if [[ -f "$dr/mailpit.tf" ]]; then fail "mailpit.tf must be deleted"; fi
grep -Fq 'sensitive   = true' "$dr/outputs.tf" || fail "outputs must be sensitive"
```

- [ ] **Step 2: Run isolation to verify it fails**

Run: `just --justfile examples/disaster-recovery/justfile test-isolation`
Expected: FAIL (e.g. "main.tf must declare module k8s_source").

- [ ] **Step 3: Add aliased providers in `providers.tf`**

Declare `helm = { source = "hashicorp/helm", version = "3.1.1" }` in `required_providers`; keep `kubernetes ~> 2.35` and `sops`. Add four blocks:

```hcl
provider "kubernetes" {
  alias       = "source"
  config_path = "${path.module}/../../kubeconfig-k3d-dr-source"
}

provider "kubernetes" {
  alias       = "recovery"
  config_path = "${path.module}/../../kubeconfig-k3d-dr-recovery"
}

provider "helm" {
  alias      = "source"
  kubernetes = { config_path = "${path.module}/../../kubeconfig-k3d-dr-source" }
}

provider "helm" {
  alias      = "recovery"
  kubernetes = { config_path = "${path.module}/../../kubeconfig-k3d-dr-recovery" }
}
```

Keep `provider "sops" {}`. Remove the default `provider "kubernetes" {}` block.

- [ ] **Step 4: Rewrite `main.tf`**

Remove `locals.dr`, `local._ws`, `check "dr_workspace"`, and `resource "kubernetes_config_map_v1" "coredns_custom"`. Add two module blocks. Copy every other current `module "k8s"` input verbatim, substituting the role values:

```hcl
module "k8s_source" {
  source    = "../../terraform"
  providers = { kubernetes = kubernetes.source, helm = helm.source }

  env = "k3ddrsrc"

  cloudnative_pg_enabled      = var.cloudnative_pg_enabled
  postgresql_backup_enabled   = true
  postgresql_restore_from_object_store = false
  # ...all other inputs copied from the old module "k8s" block...
}

module "k8s_recovery" {
  source    = "../../terraform"
  providers = { kubernetes = kubernetes.recovery, helm = helm.recovery }

  env = "k3ddrrec"

  cloudnative_pg_enabled      = var.cloudnative_pg_enabled
  postgresql_backup_enabled   = false
  postgresql_restore_from_object_store = true
  postgresql_restore_cluster_name      = "postgresql"
  # postgresql_restore_destination_path intentionally omitted: the module falls back
  # to the shared postgresql_backup_s3_destination_path (keeps bucket overrides consistent).
  # ...all other inputs copied from the old module "k8s" block...
}
```

Keep the shared `data "sops_file"` and `local.secrets`.

- [ ] **Step 5: Delete `mailpit.tf`**

Run: `rm examples/disaster-recovery/mailpit.tf`

- [ ] **Step 6: Replace `outputs.tf`**

```hcl
output "argocd_admin_password_source" {
  description = "Argo CD admin password (source cluster)"
  value       = module.k8s_source.argocd_admin_password
  sensitive   = true
}

output "argocd_admin_password_recovery" {
  description = "Argo CD admin password (recovery cluster)"
  value       = module.k8s_recovery.argocd_admin_password
  sensitive   = true
}
```

- [ ] **Step 7: Prune `variables.tf`**

Remove the `env`, `mailpit_enabled`, `postgresql_restore_cluster_name`, and `postgresql_restore_destination_path` variable blocks. Leave `cloudnative_pg_enabled`, `postgresql_backup_s3_*`, and the rest.

- [ ] **Step 8: Re-init (updates lock), format, validate**

Run:
```bash
terraform -chdir=examples/disaster-recovery init -input=false
terraform -chdir=examples/disaster-recovery fmt -check
terraform -chdir=examples/disaster-recovery workspace select default
terraform -chdir=examples/disaster-recovery validate
```
Expected: init adds the `helm` provider; `fmt -check` clean; `validate` Success. `git status` shows `examples/disaster-recovery/.terraform.lock.hcl` modified — commit it.

- [ ] **Step 9: Verify (static tier)**

Run:
```bash
terraform -chdir=examples/disaster-recovery fmt -check
terraform -chdir=examples/disaster-recovery validate
just --justfile examples/disaster-recovery/justfile test-isolation
```
Expected: fmt clean; `validate` Success; isolation PASS (provision/justfile/CI assertions still match the not-yet-changed files).

- [ ] **Step 10: Commit**

```bash
git add examples/disaster-recovery/providers.tf examples/disaster-recovery/main.tf \
  examples/disaster-recovery/outputs.tf examples/disaster-recovery/variables.tf \
  examples/disaster-recovery/tests/isolation.sh \
  examples/disaster-recovery/.terraform.lock.hcl
git rm examples/disaster-recovery/mailpit.tf
git commit -m "refactor(dr): dual module.k8s root with aliased providers"
```

---

### Task 2: `provision.sh` — targeted staged applies, default workspace, `TF_VAR` creds

**Files:**
- Modify: `examples/disaster-recovery/scripts/provision.sh`
- Modify: `examples/disaster-recovery/tests/isolation.sh`

**Interfaces:**
- Consumes: module instances and outputs from Task 1.
- Produces: `provision.sh <role>` runs only `-target=module.k8s_<role>`; reads `argocd_admin_password_<role>`.

- [ ] **Step 1: Add provision.sh assertions to `tests/isolation.sh` (make them fail)**

```bash
grep -Fq -- '-target=module.k8s_source' "$prov" || fail "provision.sh must target module.k8s_source"
grep -Fq -- '-target=module.k8s_recovery' "$prov" || fail "provision.sh must target module.k8s_recovery"
grep -Fq 'workspace select default' "$prov" || fail "provision.sh must select default workspace"
grep -Fq 'TF_VAR_postgresql_backup_s3_access_key' "$prov" || fail "provision.sh must use TF_VAR for S3 access key"
if grep -q -- '-var=postgresql_backup_s3_access_key' "$prov"; then fail "S3 access key must not be passed via -var"; fi
if grep -q 'workspace select "\$workspace"' "$prov"; then fail "provision.sh must not select the role as a workspace"; fi
grep -Fq 'argocd_admin_password_${role}' "$prov" || fail "provision.sh must read the role-scoped admin password output"
```

- [ ] **Step 2: Run isolation to verify it fails**

Run: `just --justfile examples/disaster-recovery/justfile test-isolation`
Expected: FAIL ("provision.sh must target module.k8s_source").

- [ ] **Step 3: Rewrite `provision.sh` role handling**

- Replace `terraform workspace select "$workspace" || ... workspace new` with `terraform workspace select default`.
- Set `role="$workspace"` and add `target=(-target="module.k8s_${role}")`; include `"${target[@]}"` in the `apply()` function and in every direct `terraform ... apply`.
- Rewrite `in_state` checks to role-scoped addresses: `module.k8s_${role}.helm_release.argocd[0]`, `module.k8s_${role}.kubernetes_manifest.argocd_root[0]`, `module.k8s_${role}.pocketid_client.argocd[0]`.
- In `wait_root_app_synced_healthy`, read `terraform output -raw "argocd_admin_password_${role}"`.
- Drop `-var=env=…`, `-var=mailpit_enabled=false`, and the recovery `-var=postgresql_restore_*` block.
- Move creds to env: `export TF_VAR_postgresql_backup_s3_access_key="${GARAGE_DEFAULT_ACCESS_KEY}"` and `export TF_VAR_postgresql_backup_s3_secret_key="${GARAGE_DEFAULT_SECRET_KEY}"`. Keep `-var=postgresql_backup_s3_endpoint`, `-var=postgresql_backup_s3_bucket`, `-var=postgresql_backup_s3_destination_path` (non-secret).

- [ ] **Step 4: Verify (static tier + targeted plan)**

Run:
```bash
bash -n examples/disaster-recovery/scripts/provision.sh
terraform -chdir=examples/disaster-recovery validate
just --justfile examples/disaster-recovery/justfile test-isolation
# with only the source kubeconfig present (see Verification):
terraform -chdir=examples/disaster-recovery plan -target=module.k8s_source
```
Expected: no syntax errors; `validate` Success; isolation PASS; the targeted plan succeeds without the recovery kubeconfig.

- [ ] **Step 5: Commit**

```bash
git add examples/disaster-recovery/scripts/provision.sh examples/disaster-recovery/tests/isolation.sh
git commit -m "refactor(dr): targeted provision.sh, default workspace, TF_VAR creds"
```

---

### Task 3: Justfile — `plan -destroy` before destroy; default workspace in tests

**Files:**
- Modify: `examples/disaster-recovery/justfile`
- Modify: `examples/disaster-recovery/tests/isolation.sh`

**Interfaces:**
- Consumes: role-scoped provision.sh (Task 2).
- Produces: `destroy` recipe that logs `plan -destroy` before `apply -destroy`.

- [ ] **Step 1: Add justfile assertions to `tests/isolation.sh` (make them fail)**

```bash
grep -Fq 'plan -destroy' "$jf" || fail "destroy must run plan -destroy before apply -destroy"
grep -Fq 'workspace select default' "$jf" || fail "just test-isolation must select default workspace"
if grep -q 'workspace select source' "$jf"; then fail "justfile must not select the source workspace"; fi
```

- [ ] **Step 2: Run isolation to verify it fails**

Run: `just --justfile examples/disaster-recovery/justfile test-isolation`
Expected: FAIL ("destroy must run plan -destroy…").

- [ ] **Step 3: Edit the `destroy` recipe and `test-isolation`**

In `destroy workspace kubeconfig`: replace `terraform ... workspace select "$workspace"` with `workspace select default`; before the `apply -destroy`, add a review pass:

```bash
terraform -chdir="$dr_root" plan -destroy "${target[@]}" "${tf_vars[@]}"
terraform -chdir="$dr_root" apply -destroy "${target[@]}" "${tf_vars[@]}"
```

Add a comment: `# -auto-approve is acceptable only because this is a disposable non-prod harness.` Keep the existing soft-skip behavior. In `test-isolation`, replace `workspace select source || workspace new source` with `workspace select default`.

- [ ] **Step 4: Verify (static tier)**

Run:
```bash
just --justfile examples/disaster-recovery/justfile --list >/dev/null
terraform -chdir=examples/disaster-recovery validate
just --justfile examples/disaster-recovery/justfile test-isolation
```
Expected: recipe list renders; `validate` Success; isolation PASS.

- [ ] **Step 5: Commit**

```bash
git add examples/disaster-recovery/justfile examples/disaster-recovery/tests/isolation.sh
git commit -m "refactor(dr): destroy reviews plan-destroy; tests use default workspace"
```

---

### Task 4: CI workflow — fixed names, global concurrency, cleanup, lazy-provider guard

**Files:**
- Modify: `.github/workflows/dr-test.yaml`
- Modify: `examples/disaster-recovery/tests/isolation.sh`

**Interfaces:**
- Consumes: fixed kubeconfig paths (Task 1), targeted provision.sh (Task 2).

- [ ] **Step 1: Add CI assertions to `tests/isolation.sh` (make them fail)**

```bash
grep -Fq 'cancel-in-progress: false' "$wf" || fail "dr-test must not cancel in-progress runs"
if grep -q 'DR_SOURCE_CLUSTER:' "$wf"; then fail "dr-test must use fixed cluster names"; fi
grep -Fq 'plan -target=module.k8s_source' "$wf" || fail "dr-test must guard lazy provider config"
grep -Fq 'k3d cluster delete k3d-dr-source' "$wf" || fail "dr-test must clean fixed-name clusters"
```

- [ ] **Step 2: Run isolation to verify it fails**

Run: `just --justfile examples/disaster-recovery/justfile test-isolation`
Expected: FAIL ("dr-test must not cancel in-progress runs").

- [ ] **Step 3: Edit `dr-test.yaml`**

- Remove the `DR_SOURCE_CLUSTER`, `DR_RECOVERY_CLUSTER`, `DR_SOURCE_KUBECONFIG`, `DR_RECOVERY_KUBECONFIG` env entries (use justfile defaults).
- Set `concurrency.group: dr-test-global` and `cancel-in-progress: false`.
- Add a pre-run cleanup step that deletes `k3d-dr-source`/`k3d-dr-recovery`, removes their kubeconfigs and `examples/disaster-recovery/terraform.tfstate`, and runs `terraform workspace select default`.
- After `k3d up source` and before `k3d up recovery`, add a step: `terraform -chdir=examples/disaster-recovery plan -target=module.k8s_source` (fails the job if it errors).

- [ ] **Step 4: Verify (static tier)**

Run:
```bash
terraform -chdir=examples/disaster-recovery validate
just --justfile examples/disaster-recovery/justfile test-isolation
```
Expected: `validate` Success; isolation PASS.

- [ ] **Step 5: Commit**

```bash
git add .github/workflows/dr-test.yaml examples/disaster-recovery/tests/isolation.sh
git commit -m "ci(dr): fixed names, serialized runs, lazy-provider guard"
```

---

### Task 5: README — new flow, state migration, single-operator note

**Files:**
- Modify: `examples/disaster-recovery/README.md`
- Modify: `examples/disaster-recovery/tests/isolation.sh`

- [ ] **Step 1: Add README assertions to `tests/isolation.sh` (make them fail)**

```bash
readme="$dr/README.md"
grep -Fq 'no bare' "$readme" || fail "README must warn against bare apply/destroy"
grep -Fq 'single-operator' "$readme" || fail "README must note single-operator local state"
grep -Fq 'terraform.tfstate.d' "$readme" || fail "README must describe old workspace state cleanup"
```

- [ ] **Step 2: Run isolation to verify it fails**

Run: `just --justfile examples/disaster-recovery/justfile test-isolation`
Expected: FAIL ("README must warn against bare apply/destroy").

- [ ] **Step 3: Rewrite the README "Workspaces and Argo profile" and "Cleanup" sections**

Document: one root + two modules; hardcoded kubeconfig paths; `-target` is the only supported apply path (no bare `terraform apply`/`destroy`); a **full** `terraform plan` needs **both** kubeconfigs; single-operator local state (no locking); migration = destroy old clusters and delete `examples/disaster-recovery/terraform.tfstate.d/`; role-scoped outputs `argocd_admin_password_source|recovery`.

- [ ] **Step 4: Verify (static tier)**

Run:
```bash
terraform -chdir=examples/disaster-recovery validate
just --justfile examples/disaster-recovery/justfile test-isolation
```
Expected: `validate` Success; isolation PASS.

- [ ] **Step 5: Commit**

```bash
git add examples/disaster-recovery/README.md examples/disaster-recovery/tests/isolation.sh
git commit -m "docs(dr): single-root flow, state migration, single-operator note"
```

---

### Task 6: Live k3d verification (required before "done")

**Files:** none (evidence only)

- [ ] **Step 1: Clean leftover clusters, Garage projects, and state**

Prior runs (including the old workspace-based harness) leave clusters under other names (e.g. `k3d-dr-src-live`/`k3d-dr-rec-live`) and Garage compose projects (e.g. `dr-live-e2e`). Remove only DR resources — **never** `k3d-homelab-sandbox`.

```bash
# Any leftover DR k3d cluster (matches k3d-dr-*, not k3d-homelab-sandbox)
for c in $(k3d cluster list -o json | yq '.[].name' | grep -E '^k3d-dr-'); do
  k3d cluster delete "$c"
done
# Leftover Garage compose projects
for p in dr-local dr-live-e2e disaster-recovery; do
  docker compose -p "$p" -f examples/disaster-recovery/compose.yml down -v || true
done
# Stale kubeconfigs and workspace/local state
rm -f kubeconfig-k3d-dr-source kubeconfig-k3d-dr-recovery
rm -rf examples/disaster-recovery/terraform.tfstate.d \
       examples/disaster-recovery/.terraform/environment
```

Expected: `k3d cluster list` shows no `k3d-dr-*` clusters; the DR Garage project(s) are gone.

- [ ] **Step 2: Run the full offline E2E**

Run: `just --justfile examples/disaster-recovery/justfile ci-e2e`
Expected: Garage up → source k3d → provision-source → marker → backup → recovery k3d → provision-recovery → restore-check, all green.

- [ ] **Step 3: Capture evidence**

Record in the PR: Argo Applications Synced/Healthy for the allowlisted set on both clusters; `Cluster/postgresql` `phase: Cluster in healthy state` on source and `mode: recovery` on recovery; `Backup` Completed; `restore-check` `restore_match=yes`; source untouched. Do not commit secrets/OTP/age keys.

- [ ] **Step 4: Teardown**

Run: `just --justfile examples/disaster-recovery/justfile destroy-all` then `k3d cluster delete k3d-dr-source k3d-dr-recovery` and `docker compose -f examples/disaster-recovery/compose.yml down -v`.

---

## Merge-time follow-up (not part of this plan's tasks)

`argocd/profiles/disaster-recovery-test/kustomization.yaml` pins the ApplicationSet git revision to `refactor/examples-dr`. After this branch merges to `master`, set those pins back to `HEAD` (or drop the ops).
