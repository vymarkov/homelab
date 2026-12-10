# DR Terraform-owned CNPG Cluster Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** On the disaster-recovery harness, Terraform owns the CNPG Cluster on both workspaces; recovery mode is selected only via `postgresql_restore_*` TF vars (no Argo valueFiles patch).

**Architecture:** Disable Argo `platform-cnpg-cluster-helm` in `disaster-recovery-test`. Source applies `helm_release.postgresql_cluster` in standalone + host Garage backups; recovery applies the same release with `mode: recovery` / object_store. Operator stays Argo. Remove `patch_cnpg_recovery`.

**Tech Stack:** Terraform (hashicorp/helm cluster chart 0.8.1), Argo CD features overlay, k3d, bash/`just`, host Compose Garage.

**Spec:** [docs/superpowers/specs/2026-11-14-dr-tf-owned-cnpg-recovery-design.md](../specs/2026-11-14-dr-tf-owned-cnpg-recovery-design.md)

## Global Constraints

- Prod unchanged: `cloudnative_pg_enabled=false` outside DR.
- CNPG **operator** stays Argo (`platform-cnpg-operator`); do not revive `ensure-cnpg-operator.sh`.
- Canonical object path: `s3://cnpg/cluster/postgresql` (provision `dest` + restore destination).
- No dual-write: DR overlay must not enable `platform-cnpg-cluster-helm`.
- Offline defaults (`DR_NO_TAILSCALE=1`) stay; only Cluster ownership / wait list change.
- Ask before inventing unrelated new toggles under `examples/complete/`. DR may add a chicken-egg override var (same class as existing `argocd_root_app_enabled`).

## File map

| File | Responsibility |
| --- | --- |
| `terraform/postgresql.tf` | Align backup/restore `s3.path` with `destinationPath` prefix |
| `examples/disaster-recovery/main.tf` | Per-workspace `cloudnative_pg_*` / restore / backup flags |
| `examples/disaster-recovery/variables.tf` | Optional `cloudnative_pg_enabled` override; restore destination passthrough if needed |
| `argocd/config/disaster-recovery-test.yaml` | Disable `platform-cnpg-cluster-helm` |
| `scripts/check-features-overlays.sh` | Expect CNPG Helm app disabled on DR overlay |
| `examples/disaster-recovery/scripts/provision.sh` | Drop patch; wait CRDs; pass restore vars; trim `ARGO_WAIT_APPS` |
| `examples/disaster-recovery/tests/isolation.sh` | Assert TF ownership contract |
| `examples/disaster-recovery/README.md` | Document TF-owned Cluster + restore vars |

---

### Task 1: Isolation asserts for TF-owned Cluster (RED)

**Files:**
- Modify: `examples/disaster-recovery/tests/isolation.sh`
- Modify: `scripts/check-features-overlays.sh` (asserts only; overlay change is Task 3)

**Interfaces:**
- Consumes: current (wrong) Argo-owned expectations
- Produces: failing checks that encode the new contract

- [ ] **Step 1: Replace Argo-owned Cluster greps in isolation.sh**

Remove / invert these blocks:

```bash
grep -Fq 'cloudnative_pg_enabled = false' "$main_tf" \
  || fail "DR must keep cloudnative_pg_enabled = false (Argo owns Cluster)"
if grep -Eq 'cloudnative_pg_enabled[[:space:]]*=[[:space:]]*true' "$main_tf"; then
  fail "locals.dr must not enable cloudnative_pg_enabled"
fi
```

Replace with:

```bash
grep -Fq 'cloudnative_pg_enabled' "$main_tf" \
  || fail "main.tf must wire cloudnative_pg_enabled"
# Workspace maps must enable TF Cluster (literal true on both sides of locals.dr).
grep -Eq 'cloudnative_pg_enabled[[:space:]]*=[[:space:]]*true' "$main_tf" \
  || fail "locals.dr must set cloudnative_pg_enabled = true for DR workspaces"
grep -Fq 'postgresql_restore_from_object_store' "$main_tf" \
  || fail "main.tf must wire postgresql_restore_from_object_store"
# Recovery map must enable restore (source must not hardcode restore true globally).
grep -Fq 'postgresql_restore_from_object_store = true' "$main_tf" \
  || fail "recovery workspace must set postgresql_restore_from_object_store = true"
grep -Fq 'postgresql_restore_cluster_name' "$main_tf" \
  || fail "main.tf must wire postgresql_restore_cluster_name"
grep -Fq 'postgresql_restore_destination_path' "$main_tf" \
  || fail "main.tf must wire postgresql_restore_destination_path"
```

- [ ] **Step 2: Invert patch / overlay expectations**

Replace requirements that `patch_cnpg_recovery` / `values-dr-host-s3` are wired for live Cluster:

```bash
# Must NOT remain:
if grep -Fq 'patch_cnpg_recovery' "$prov"; then
  fail "provision.sh must not define patch_cnpg_recovery (TF owns recovery mode)"
fi
if grep -Fq 'ignoreApplicationDifferences' "$prov"; then
  fail "provision.sh must not set AppSet ignoreApplicationDifferences for CNPG patch"
fi

# Overlay: Cluster Helm app disabled
awk '/name: platform-cnpg-cluster-helm$/{getline; if ($0 !~ /enabled: "false"/) exit 1}' \
  "$dr_features" \
  || fail "platform-cnpg-cluster-helm must be enabled false (TF owns Cluster)"

# values-dr-*.yaml may remain on disk as reference; do NOT require overlay to layer them
if grep -Fq 'values-dr-host-s3.yaml' "$dr_features"; then
  fail "disaster-recovery-test must not layer values-dr-host-s3.yaml (TF owns Cluster)"
fi
if grep -Fq 'values-dr-recovery.yaml' "$dr_features"; then
  fail "disaster-recovery-test must not layer values-dr-recovery.yaml"
fi
```

Remove the old asserts that required `values-dr-host-s3.yaml` in the overlay and that required `patch_cnpg_recovery` / recovery valueFiles in provision.

Keep optional file-existence checks for `values-dr-host-s3.yaml` / `values-dr-recovery.yaml` **or** drop them (YAGNI: drop — files may stay unreferenced).

- [ ] **Step 3: Offline ARGO_WAIT_APPS must not wait on Cluster Helm apps**

```bash
echo "$offline_wait" | grep -Fq 'platform-cnpg-cluster-helm' \
  && fail "offline ARGO_WAIT_APPS must not include platform-cnpg-cluster-helm"
echo "$offline_wait" | grep -Fq 'platform-cnpg-cluster,' \
  && fail "offline ARGO_WAIT_APPS must not include platform-cnpg-cluster"
# still require operator + verdaccio (existing asserts)
```

Also require provision waits for CNPG CRDs before TF Cluster apply:

```bash
grep -Fq 'clusters.postgresql.cnpg.io' "$prov" \
  || fail "provision.sh must wait for CNPG Cluster CRD before TF Cluster apply"
grep -Fq 'postgresql_restore_from_object_store' "$prov" \
  || fail "provision.sh must pass postgresql_restore_from_object_store on recovery"
```

- [ ] **Step 4: Update check-features-overlays.sh DR CNPG block**

Replace the block that requires `values-dr-host-s3.yaml` with:

```bash
dr_test_after=$(merge_enabled "$features" argocd/config/disaster-recovery-test.yaml)
dr_test_cnpg_en=$(echo "$dr_test_after" | yq -r \
  '.[] | select(.name == "platform-cnpg-cluster-helm") | .enabled')
if [[ "$dr_test_cnpg_en" != "false" ]]; then
  echo "disaster-recovery-test platform-cnpg-cluster-helm must be enabled false (TF owns Cluster); got: ${dr_test_cnpg_en:-<none>}" >&2
  exit 1
fi
```

- [ ] **Step 5: Run isolation + check-features — expect FAIL**

```bash
devbox run -- bash examples/disaster-recovery/tests/isolation.sh
devbox run -- bash scripts/check-features-overlays.sh
```

Expected: FAIL on new asserts (main.tf still Argo-owned; overlay still enables Cluster Helm).

- [ ] **Step 6: Commit**

```bash
git add examples/disaster-recovery/tests/isolation.sh scripts/check-features-overlays.sh
git commit -m "$(cat <<'EOF'
test(dr): expect TF-owned CNPG Cluster on disaster-recovery

EOF
)"
```

---

### Task 2: Wire DR `main.tf` / variables for TF Cluster + restore

**Files:**
- Modify: `examples/disaster-recovery/main.tf`
- Modify: `examples/disaster-recovery/variables.tf`
- Test: `examples/disaster-recovery/tests/isolation.sh`

**Interfaces:**
- Consumes: module vars `cloudnative_pg_enabled`, `postgresql_restore_*`, `postgresql_backup_enabled`
- Produces: workspace-selected flags; optional root override for greenfield

- [ ] **Step 1: Add DR variables for chicken-egg + restore destination**

In `examples/disaster-recovery/variables.tf`:

```hcl
variable "cloudnative_pg_enabled" {
  description = "Override locals.dr cloudnative_pg_enabled (null = use workspace map). Use false on early greenfield applies before CNPG CRDs exist."
  type        = bool
  default     = null
}

variable "postgresql_restore_from_object_store" {
  description = "Override locals.dr restore flag (null = use workspace map)."
  type        = bool
  default     = null
}

variable "postgresql_restore_cluster_name" {
  description = "Source cluster name in object store for recovery"
  type        = string
  default     = "postgresql"
}

variable "postgresql_restore_destination_path" {
  description = "Object-store destinationPath for recovery (must match source backups)"
  type        = string
  default     = ""
}
```

Note: `default = null` on bool requires Terraform ≥1.1 / no type restriction issue — if the repo’s TF rejects `bool` + `null`, use:

```hcl
type = bool
default = true  # only for cloudnative_pg — BAD for override
```

Prefer:

```hcl
variable "cloudnative_pg_enabled" {
  type    = bool
  default = true
}
```

and have provision pass `-var='cloudnative_pg_enabled=false'` on early applies (simpler, no null). **Use this simpler shape** unless you already use nullable elsewhere in the wrapper.

Final recommendation for implementer:

```hcl
variable "cloudnative_pg_enabled" {
  description = "Enable TF helm_release.postgresql_cluster. Provision sets false until CNPG CRDs exist."
  type        = bool
  default     = true
}
```

Workspace map still documents intent; module input = `var.cloudnative_pg_enabled` gated with backup/restore from `local._ws` (see Step 2). Early provision applies pass `-var='cloudnative_pg_enabled=false'`.

- [ ] **Step 2: Update `locals.dr` and module wiring in main.tf**

```hcl
locals {
  secrets                         = yamldecode(data.sops_file.secrets.raw)
  tailscale_nameserver_cluster_ip = "10.43.0.20"

  dr = {
    source = {
      argocd_features_profile             = "disaster-recovery-test"
      postgresql_backup_enabled           = true
      postgresql_restore_from_object_store = false
      postgresql_restore_cluster_name     = "postgresql"
    }
    recovery = {
      argocd_features_profile             = "disaster-recovery-test"
      postgresql_backup_enabled           = false
      postgresql_restore_from_object_store = true
      postgresql_restore_cluster_name     = "postgresql"
    }
  }
  _ws = local.dr[terraform.workspace]
}
```

Module arguments (replace the hardcoding):

```hcl
  cloudnative_pg_enabled = var.cloudnative_pg_enabled

  postgresql_backup_enabled = (
    var.postgresql_backup_enabled && local._ws.postgresql_backup_enabled
  )

  # ... existing postgresql_backup_s3_* ...

  postgresql_restore_from_object_store = local._ws.postgresql_restore_from_object_store
  postgresql_restore_cluster_name      = (
    var.postgresql_restore_cluster_name != ""
    ? var.postgresql_restore_cluster_name
    : local._ws.postgresql_restore_cluster_name
  )
  postgresql_restore_destination_path = (
    var.postgresql_restore_destination_path != ""
    ? var.postgresql_restore_destination_path
    : var.postgresql_backup_s3_destination_path
  )
```

Header comment: TF owns Cluster on both workspaces; Argo owns operator only.

- [ ] **Step 3: Align TF chart S3 path with destination prefix**

In `terraform/postgresql.tf`, backups and recovery currently set `s3.path = "/"`. When `destinationPath` is `s3://cnpg/cluster/postgresql`, set path to match barman layout used by prior Argo overlays:

```hcl
  postgresql_backup_s3_path = (
    startswith(local.postgresql_backup_destination_path, "s3://") && length(split("/", local.postgresql_backup_destination_path)) > 3
    ? "/${join("/", slice(split("/", local.postgresql_backup_destination_path), 3, length(split("/", local.postgresql_backup_destination_path))))}"
    : "/"
  )
```

Use `local.postgresql_backup_s3_path` in both `postgresql_backups_helm.s3.path` and restore `recovery.s3.path`. For restore `destinationPath`, use `var.postgresql_restore_destination_path` when non-empty, else `local.postgresql_backup_destination_path`.

Simpler acceptable alternative (if slice logic is too noisy): hardcode path `/cluster/postgresql` whenever bucket is `cnpg` and destination contains `cluster/postgresql`. Prefer one clear local; do not leave restore on `"/"` while destination is `s3://cnpg/cluster/postgresql` if chart treats them independently.

Also ensure restore branch uses the same endpoint/bucket/keys locals as backups (already true).

- [ ] **Step 4: Run isolation — expect still FAIL on overlay/provision**

```bash
devbox run -- bash examples/disaster-recovery/tests/isolation.sh
```

Expected: main.tf asserts PASS; overlay / provision asserts still FAIL.

- [ ] **Step 5: Commit**

```bash
git add examples/disaster-recovery/main.tf examples/disaster-recovery/variables.tf terraform/postgresql.tf
git commit -m "$(cat <<'EOF'
feat(dr): TF-own CNPG Cluster and pass recovery restore vars

EOF
)"
```

---

### Task 3: Disable Argo Cluster Helm on DR overlay

**Files:**
- Modify: `argocd/config/disaster-recovery-test.yaml`
- Test: `scripts/check-features-overlays.sh`, `examples/disaster-recovery/tests/isolation.sh`

**Interfaces:**
- Consumes: Task 1 overlay asserts
- Produces: `platform-cnpg-cluster-helm` enabled false for DR profile

- [ ] **Step 1: Edit disaster-recovery-test.yaml**

```yaml
# Single DR test overlay (source + recovery). No Tailscale/OIDC apps.
# CNPG Cluster is Terraform-owned (cloudnative_pg_enabled); keep Helm app off.
- name: platform-cnpg-cluster-helm
  enabled: "false"
- name: app-verdaccio
  enabled: "true"
# ... rest unchanged ...
```

Remove `valueFiles` for host-s3 / recovery.

- [ ] **Step 2: Run check-features + isolation**

```bash
devbox run -- bash scripts/check-features-overlays.sh
devbox run -- bash examples/disaster-recovery/tests/isolation.sh
```

Expected: overlay asserts PASS; provision.sh asserts may still FAIL until Task 4.

- [ ] **Step 3: Commit**

```bash
git add argocd/config/disaster-recovery-test.yaml
git commit -m "$(cat <<'EOF'
fix(dr): disable Argo CNPG Cluster Helm on disaster-recovery-test

EOF
)"
```

---

### Task 4: provision.sh — CRD wait, restore vars, drop patch

**Files:**
- Modify: `examples/disaster-recovery/scripts/provision.sh`
- Test: `examples/disaster-recovery/tests/isolation.sh`

**Interfaces:**
- Consumes: Task 2 module wiring; Garage `dest`
- Produces: greenfield-safe apply; recovery restore without Argo patch

- [ ] **Step 1: Delete `patch_cnpg_recovery` entirely**

Remove the function (wipe/AppSet ignoreDifferences/valueFiles patch/initdb race loop) and the call:

```bash
if [[ "$workspace" == "recovery" ]]; then
  patch_cnpg_recovery
fi
```

- [ ] **Step 2: Trim offline `ARGO_WAIT_APPS`**

```bash
export ARGO_WAIT_APPS="${ARGO_WAIT_APPS:-platform-cnpg-operator,platform-reloader,app-verdaccio}"
```

- [ ] **Step 3: Add restore vars + early `cloudnative_pg_enabled=false`**

Extend `tf_vars` for recovery:

```bash
tf_vars=(
  -var="env=${dr_env}"
  -var="postgresql_backup_s3_endpoint=${endpoint}"
  -var="postgresql_backup_s3_bucket=${S3_BUCKET:-cnpg}"
  -var="postgresql_backup_s3_access_key=${GARAGE_DEFAULT_ACCESS_KEY}"
  -var="postgresql_backup_s3_secret_key=${GARAGE_DEFAULT_SECRET_KEY}"
  -var="postgresql_backup_s3_destination_path=${dest}"
)
if [[ "$workspace" == "recovery" ]]; then
  tf_vars+=(
    -var="postgresql_restore_destination_path=${dest}"
    -var="postgresql_restore_cluster_name=postgresql"
  )
fi
```

(`postgresql_restore_from_object_store` comes from `locals.dr` / workspace — do not pass false globally.)

On every **early** greenfield apply (root off / root on / oidc false before CRDs), append:

```bash
-var='cloudnative_pg_enabled=false'
```

- [ ] **Step 4: Wait for CNPG CRDs, then final apply with Cluster**

After pin / Layer-3 skip path (once ApplicationSet is syncing), before the apply that should create the Cluster — or after the last `cloudnative_pg_enabled=false` apply — wait:

```bash
wait_cnpg_crd() {
  echo "Waiting for CRD clusters.postgresql.cnpg.io"
  local i
  for i in $(seq 1 90); do
    if kubectl get crd clusters.postgresql.cnpg.io >/dev/null 2>&1; then
      echo "CNPG Cluster CRD present"
      return 0
    fi
    sleep 5
  done
  echo "CNPG Cluster CRD missing; operator not ready" >&2
  kubectl -n argocd get application platform-cnpg-operator -o wide >&2 || true
  return 1
}
```

Then:

```bash
wait_cnpg_crd
apply   # uses var.cloudnative_pg_enabled default true → TF Cluster
```

Ensure the OIDC-already-in-state path also calls `wait_cnpg_crd` before `apply` when Cluster is not yet in state (or always wait — cheap if CRD exists).

- [ ] **Step 5: Run isolation — expect PASS**

```bash
devbox run -- bash examples/disaster-recovery/tests/isolation.sh
devbox run -- bash scripts/check-features-overlays.sh
```

Expected: PASS.

- [ ] **Step 6: Commit**

```bash
git add examples/disaster-recovery/scripts/provision.sh
git commit -m "$(cat <<'EOF'
feat(dr): apply TF CNPG recovery mode; drop Argo valueFiles patch

EOF
)"
```

---

### Task 5: README

**Files:**
- Modify: `examples/disaster-recovery/README.md`

- [ ] **Step 1: Update workspace table / ownership notes**

Document:

| Workspace | Cluster owner | Mode |
| --- | --- | --- |
| `source` | Terraform `helm_release.postgresql_cluster` | standalone + backups → host Garage |
| `recovery` | Terraform same release | `postgresql_restore_from_object_store=true` (`mode: recovery`) |

- Argo `platform-cnpg-cluster-helm` is **disabled** on `disaster-recovery-test`.
- Operator remains Argo `platform-cnpg-operator`.
- No `patch_cnpg_recovery`.
- Path `s3://cnpg/cluster/postgresql`; pin `GARAGE_S3_PORT=19091`.

- [ ] **Step 2: Commit**

```bash
git add examples/disaster-recovery/README.md
git commit -m "$(cat <<'EOF'
docs(dr): document TF-owned CNPG Cluster and restore vars

EOF
)"
```

---

### Task 6: Live verify (`ci-e2e`)

**Files:**
- None required if prior tasks green; fix only if e2e fails

**Interfaces:**
- Consumes: full harness
- Produces: evidence for acceptance

- [ ] **Step 1: Ensure Docker + branch manifests reachable**

Push branch if Argo `targetRevision` pin requires remote commits (same as prior DR work). Local-only pin may work if profile already points at the branch.

- [ ] **Step 2: Run e2e**

```bash
devbox run -- just -f examples/disaster-recovery/justfile ci-e2e
```

Expected: source backup → recovery TF restore → `restore-check` finds marker; exit 0.

- [ ] **Step 3: If restore fails, diagnose before more design**

```bash
eval "$(just -f examples/disaster-recovery/justfile k3d-env-recovery)"  # or project equivalent
kubectl -n postgresql get cluster,pods,jobs,pvc -o wide
kubectl -n postgresql get cluster postgresql -o yaml | yq '.spec.bootstrap'
```

Do **not** reintroduce Argo valueFiles patch. Prefer TF values / wipe PVC + `terraform apply -replace=module.k8s.helm_release.postgresql_cluster[0]` if a prior initdb Cluster contaminated the namespace.

- [ ] **Step 4: Commit only if fixes landed**

```bash
git add -A  # only intentional fix files
git commit -m "$(cat <<'EOF'
fix(dr): make TF-owned CNPG recovery pass ci-e2e

EOF
)"
```

---

## Spec coverage checklist

| Spec requirement | Task |
| --- | --- |
| TF owns Cluster both workspaces | 2 |
| Recovery via `postgresql_restore_*` only | 2, 4 |
| Argo Cluster Helm off on DR overlay | 3 |
| Delete `patch_cnpg_recovery` | 4 |
| Align S3 destination/path | 2 |
| Trim `ARGO_WAIT_APPS` | 4 |
| Isolation / check-features / README | 1, 3, 5 |
| Live `ci-e2e` / restore-check | 6 |
| No `ensure-cnpg-operator.sh` | unchanged; isolation still forbids |

## Self-review notes

- No TBD placeholders.
- Chicken-egg: explicit `-var cloudnative_pg_enabled=false` + CRD wait (Task 4).
- `values-dr-*.yaml` may remain unused; not deleted in this plan (spec follow-up).
