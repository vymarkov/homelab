# DR Harness: Manifests + Thin Recipes Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Delete `examples/disaster-recovery/scripts/` and run the same k3d CNPG backup/restore proof with committed Kubernetes manifests plus thin `just` recipes, and commit the Argo branch pin instead of repinning at runtime.

**Architecture:** Stateful steps (marker insert, backup, restore check) become static Kubernetes manifests under `manifests/`, applied and awaited with `kubectl apply` / `kubectl wait` one-liners. All shared values are `just` variables (no bash functions). The runtime `pin_git_revision` mutator is replaced by a committed `targetRevision` in `argocd/root-app.yaml` plus a DR-profile `templatePatch` overlay, guarded by a stale-pin check.

**Tech Stack:** `just` 1.58.0, k3d 5.9.0, kubectl 1.33.3, Terraform 1.15.0, CloudNativePG (operator chart `cloudnative-pg` 0.29.0, cluster chart `0.8.1`), host Compose Garage.

**Spec:** `docs/superpowers/specs/2026-11-14-dr-inline-scripts-design.md`

## Global Constraints

- No `examples/disaster-recovery/scripts/*.sh`; no bash helper functions, `awk`, or `yq` parsing anywhere in the harness.
- Every `kubectl wait` carries an explicit `--timeout` (kubectl default is 30s).
- Static manifests are delete-before-apply (`kubectl delete -f … --ignore-not-found`) so re-runs re-execute.
- One canonical run id: env `DR_RUN_ID`; recipes never mint their own.
- CNPG connection: `PGHOST=postgresql-rw.postgresql.svc.cluster.local`, `PGPORT=5432`, `PGDATABASE=app`; `PGUSER`/`PGPASSWORD` via `secretKeyRef` from Secret `postgresql-app` (keys `username`/`password`).
- Operator wait is `kubectl`-based (no `argocd` CLI, no port-forward).
- Do not commit secrets, OTP, or age keys. `examples/disaster-recovery/.env` is committed test-only.
- AGENTS.md **Required live k3d verify** applies: the final task must run `just ci-e2e` on Docker/k3d. If Docker/k3d is unavailable, stop and say so — do not claim success.

## Review Focus

- **Recovery auth:** the restored `app` role's password must match the recovery `postgresql-app` Secret, or the restore-check Job cannot connect. If CNPG does not reconcile it, fall back to the `postgresql-superuser` Secret (`enableSuperuserAccess = true`). Pinned by Task 5 / Task 11.
- **Re-run false green:** a completed Job/Backup makes `kubectl apply` a no-op and `kubectl wait` succeed without doing work. Pinned by Tasks 3–5 (delete-before-apply) and Task 11.
- **Run-id divergence:** `marker-insert`, `backup-now`, `restore-check` are separate `just` processes; a per-recipe id would make the restore proof vacuous. Pinned by Task 3 and Task 8.
- **Wait timeout:** default 30s fails long jobs/backups. Pinned by every wait step in Tasks 3–6.
- **Forgotten branch revert:** a committed non-HEAD pin reaching master. Pinned by Task 1's guard.

---

### Task 1: Commit the Argo branch pin and add the stale-pin guard

**Files:**
- Modify: `argocd/root-app.yaml:18-19`
- Modify: `argocd/profiles/disaster-recovery-test/kustomization.yaml`
- Modify: `examples/disaster-recovery/tests/isolation.sh`

**Interfaces:**
- Produces: `argocd/root-app.yaml` `spec.source.targetRevision` = the working branch (`refactor/examples-dr`) and a DR-profile op that rewrites ApplicationSet `templatePatch` `targetRevision: HEAD` → that branch. Later tasks assume these are committed.

- [ ] **Step 1: Write the failing guard**

In `examples/disaster-recovery/tests/isolation.sh`, replace the single-profile pin assertion (the line requiring `refactor/examples-dr` in `$dr_prof`) with a branch-aware guard block:

```bash
root_app="$root/argocd/root-app.yaml"
profile="$root/argocd/profiles/disaster-recovery-test/kustomization.yaml"
rev="$(yq -r '.spec.source.targetRevision' "$root_app")"
# Push to master (or a PR whose base is master) must ship HEAD.
if [[ "${GITHUB_REF_NAME:-}" == "master" || "${GITHUB_BASE_REF:-}" == "master" ]]; then
  [[ "$rev" == "HEAD" ]] || fail "root-app.yaml targetRevision must be HEAD when targeting master (got $rev)"
fi
# A non-HEAD pin must be consistent across root and the DR profile.
if [[ "$rev" != "HEAD" ]]; then
  grep -Fq "$rev" "$profile" || fail "DR profile must pin the same revision as root-app.yaml ($rev)"
fi
```

- [ ] **Step 2: Run the guard to verify it fails**

Run: `bash -n examples/disaster-recovery/tests/isolation.sh && devbox run -- just --justfile examples/disaster-recovery/justfile test-isolation`
Expected: FAIL — `root-app.yaml` currently pins `HEAD` while the branch is `refactor/examples-dr` and the profile pins `refactor/examples-dr`, so the consistency branch is skipped and the old `refactor/examples-dr` assertion (if still present) fails. (If the old assertion was already removed, force a failure by temporarily setting `rev` to a nonexistent value once, confirm FAIL, then continue.)

- [ ] **Step 3: Commit the pin**

In `argocd/root-app.yaml`, set:

```yaml
    targetRevision: refactor/examples-dr
```

In `argocd/profiles/disaster-recovery-test/kustomization.yaml`, add a `patches` entry (same target ApplicationSet `homelab`) that rewrites the app `targetRevision`:

```yaml
  - target:
      group: argoproj.io
      kind: ApplicationSet
      name: homelab
    patch: |-
      - op: replace
        path: /spec/templatePatch
        value: |
          {{- $createNamespace := "true" }}
          ... (the exact current templatePatch body, with both
          `targetRevision: HEAD` occurrences changed to
          `targetRevision: refactor/examples-dr`) ...
```

(Use `argocd/bootstrap/applicationset.yaml:56-149` verbatim as the value, changing the two `targetRevision: HEAD` lines at `:93` and `:98`.)

- [ ] **Step 4: Run the guard to verify it passes**

Run: `devbox run -- just --justfile examples/disaster-recovery/justfile test-isolation`
Expected: PASS (pin present; `rev` consistent with the profile). Other pre-existing failures unrelated to this task are acceptable only if they predate the change — note them.

- [ ] **Step 5: Commit**

```bash
git add argocd/root-app.yaml argocd/profiles/disaster-recovery-test/kustomization.yaml examples/disaster-recovery/tests/isolation.sh
git commit -m "feat(dr): commit the Argo branch pin and guard a stale pin"
```

---

### Task 2: Add the three manifests

**Files:**
- Create: `examples/disaster-recovery/manifests/marker-job.yaml`
- Create: `examples/disaster-recovery/manifests/backup.yaml`
- Create: `examples/disaster-recovery/manifests/restore-check-job.yaml`

**Interfaces:**
- Produces: Job `dr-marker` (ns `postgresql`), CNPG `Backup/dr-backup` (ns `postgresql`), Job `dr-restore-check` (ns `postgresql`); all read run id from `ConfigMap/dr-run` key `run_id`.

- [ ] **Step 1: Create `manifests/marker-job.yaml`**

```yaml
apiVersion: batch/v1
kind: Job
metadata:
  name: dr-marker
  namespace: postgresql
spec:
  backoffLimit: 3
  ttlSecondsAfterFinished: 600
  template:
    spec:
      restartPolicy: Never
      containers:
        - name: marker
          image: postgres:16.4
          env:
            - { name: PGHOST, value: postgresql-rw.postgresql.svc.cluster.local }
            - { name: PGPORT, value: "5432" }
            - { name: PGDATABASE, value: app }
            - name: PGUSER
              valueFrom: { secretKeyRef: { name: postgresql-app, key: username } }
            - name: PGPASSWORD
              valueFrom: { secretKeyRef: { name: postgresql-app, key: password } }
            - name: RUN_ID
              valueFrom: { configMapKeyRef: { name: dr-run, key: run_id } }
          command: ["bash", "-c"]
          args:
            - |
              set -euo pipefail
              psql -v ON_ERROR_STOP=1 -v run_id="$RUN_ID" <<'SQL'
              CREATE TABLE IF NOT EXISTS dr_marker (
                run_id      text PRIMARY KEY,
                payload     text NOT NULL,
                inserted_at timestamptz NOT NULL DEFAULT now()
              );
              INSERT INTO dr_marker (run_id, payload)
              VALUES (:'run_id', 'marker-' || :'run_id')
              ON CONFLICT (run_id) DO NOTHING;
              SQL
```

- [ ] **Step 2: Create `manifests/backup.yaml`**

```yaml
apiVersion: postgresql.cnpg.io/v1
kind: Backup
metadata:
  name: dr-backup
  namespace: postgresql
spec:
  cluster:
    name: postgresql
  method: barmanObjectStore
```

- [ ] **Step 3: Create `manifests/restore-check-job.yaml`**

```yaml
apiVersion: batch/v1
kind: Job
metadata:
  name: dr-restore-check
  namespace: postgresql
spec:
  backoffLimit: 1
  ttlSecondsAfterFinished: 600
  template:
    spec:
      restartPolicy: Never
      containers:
        - name: check
          image: postgres:16.4
          env:
            - { name: PGHOST, value: postgresql-rw.postgresql.svc.cluster.local }
            - { name: PGPORT, value: "5432" }
            - { name: PGDATABASE, value: app }
            - name: PGUSER
              valueFrom: { secretKeyRef: { name: postgresql-app, key: username } }
            - name: PGPASSWORD
              valueFrom: { secretKeyRef: { name: postgresql-app, key: password } }
            - name: RUN_ID
              valueFrom: { configMapKeyRef: { name: dr-run, key: run_id } }
          command: ["bash", "-c"]
          args:
            - |
              set -euo pipefail
              n="$(psql -tA -v ON_ERROR_STOP=1 -v run_id="$RUN_ID" \
                -c "SELECT count(*) FROM dr_marker WHERE run_id = :'run_id'")"
              if [[ "${n:-0}" -lt 1 ]]; then
                echo "marker row run_id=$RUN_ID missing on recovery" >&2
                exit 1
              fi
              echo "restore_match=yes run_id=$RUN_ID rows=$n"
```

- [ ] **Step 4: Validate the YAML parses**

Run:
```bash
for f in examples/disaster-recovery/manifests/*.yaml; do yq -e '.' "$f" >/dev/null || exit 1; done
echo ok
```
Expected: `ok`

- [ ] **Step 5: Commit**

```bash
git add examples/disaster-recovery/manifests
git commit -m "feat(dr): add marker/backup/restore-check manifests"
```

---

### Task 3: Convert `marker-insert` to a thin recipe

**Files:**
- Modify: `examples/disaster-recovery/justfile` (top: add `run_id`; `marker-insert` recipe)
- Delete: `examples/disaster-recovery/scripts/marker.sh`

**Interfaces:**
- Consumes: `manifests/marker-job.yaml` (Task 2).
- Produces: recipe `marker-insert` applies `ConfigMap/dr-run` (key `run_id`) then Job `dr-marker` on the source cluster and waits for completion. `run_id := env_var_or_default("DR_RUN_ID", "dr-local")` at justfile top.

- [ ] **Step 1: Add the run-id variable and rewrite the recipe**

Add near the other top-level variables:

```make
run_id := env_var_or_default("DR_RUN_ID", "dr-local")
manifests := justfile_directory() + "/manifests"
```

Replace the `marker-insert` recipe body:

```make
# Insert synthetic marker on the source Cluster (before backup-now).
[group('dr')]
marker-insert:
    #!/usr/bin/env bash
    set -euo pipefail
    export KUBECONFIG={{quote(source_kubeconfig)}}
    kubectl create configmap dr-run -n postgresql \
      --from-literal=run_id={{quote(run_id)}} \
      --dry-run=client -o yaml | kubectl apply -f -
    kubectl delete -f {{quote(manifests + "/marker-job.yaml")}} --ignore-not-found
    kubectl apply -f {{quote(manifests + "/marker-job.yaml")}}
    kubectl wait -n postgresql --for=condition=complete job/dr-marker --timeout=10m
```

- [ ] **Step 2: Delete the script and verify no live reference**

Run:
```bash
git rm examples/disaster-recovery/scripts/marker.sh
rg -n "marker\\.sh" examples/disaster-recovery || echo "no references"
```
Expected: `no references`

- [ ] **Step 3: Verify the recipe parses**

Run: `devbox run -- just --justfile examples/disaster-recovery/justfile --dry-run marker-insert`
Expected: prints the recipe with `dr-run` and `dr-marker` and no `marker.sh`.

- [ ] **Step 4: Commit**

```bash
git add examples/disaster-recovery/justfile examples/disaster-recovery/scripts
git commit -m "refactor(dr): marker-insert as a manifest + thin recipe"
```

---

### Task 4: Convert `backup-now` to a thin recipe

**Files:**
- Modify: `examples/disaster-recovery/justfile` (`backup-now` recipe)
- Modify: `examples/disaster-recovery/tests/isolation.sh` (the `name: postgresql` assertion on `backup-now.sh`)
- Delete: `examples/disaster-recovery/scripts/backup-now.sh`

**Interfaces:**
- Consumes: `manifests/backup.yaml` (Task 2).
- Produces: recipe `backup-now` applies `Backup/dr-backup` on the source cluster and waits for `phase=completed`.

- [ ] **Step 1: Rewrite the recipe**

```make
# Trigger a CNPG Backup CR and wait until completed.
[group('dr')]
backup-now:
    #!/usr/bin/env bash
    set -euo pipefail
    export KUBECONFIG={{quote(source_kubeconfig)}}
    kubectl delete -f {{quote(manifests + "/backup.yaml")}} --ignore-not-found
    kubectl apply -f {{quote(manifests + "/backup.yaml")}}
    kubectl wait -n postgresql --for=jsonpath='{.status.phase}'=completed backup/dr-backup --timeout=10m
```

- [ ] **Step 2: Update the isolation assertion**

In `tests/isolation.sh`, replace:
```bash
grep -Fq 'name: postgresql' "$dr/scripts/backup-now.sh" \
  || fail "backup-now must target Cluster/postgresql"
```
with a check on the manifest:
```bash
grep -Fq 'name: postgresql' "$dr/manifests/backup.yaml" \
  || fail "backup manifest must target Cluster/postgresql"
```

- [ ] **Step 3: Delete the script**

Run:
```bash
git rm examples/disaster-recovery/scripts/backup-now.sh
rg -n "backup-now\\.sh" examples/disaster-recovery || echo "no references"
```
Expected: `no references`

- [ ] **Step 4: Verify recipe + isolation**

Run: `devbox run -- just --justfile examples/disaster-recovery/justfile --dry-run backup-now`
Expected: prints `backup/dr-backup` wait, no `backup-now.sh`.

- [ ] **Step 5: Commit**

```bash
git add examples/disaster-recovery/justfile examples/disaster-recovery/tests/isolation.sh examples/disaster-recovery/scripts
git commit -m "refactor(dr): backup-now as a Backup CR + thin recipe"
```

---

### Task 5: Convert `restore-check` to a thin recipe

**Files:**
- Modify: `examples/disaster-recovery/justfile` (`restore-check` recipe)
- Delete: `examples/disaster-recovery/scripts/restore-check.sh`

**Interfaces:**
- Consumes: `manifests/restore-check-job.yaml` (Task 2), `run_id` (Task 3).
- Produces: recipe `restore-check` applies `ConfigMap/dr-run` and Job `dr-restore-check` on the recovery cluster, waits for completion, prints the Job log.

- [ ] **Step 1: Rewrite the recipe**

```make
# Prove the source marker survives backup→restore on the recovery Cluster.
[group('dr')]
restore-check:
    #!/usr/bin/env bash
    set -euo pipefail
    export KUBECONFIG={{quote(recovery_kubeconfig)}}
    kubectl create configmap dr-run -n postgresql \
      --from-literal=run_id={{quote(run_id)}} \
      --dry-run=client -o yaml | kubectl apply -f -
    kubectl delete -f {{quote(manifests + "/restore-check-job.yaml")}} --ignore-not-found
    kubectl apply -f {{quote(manifests + "/restore-check-job.yaml")}}
    kubectl wait -n postgresql --for=condition=complete job/dr-restore-check --timeout=10m
    kubectl logs -n postgresql job/dr-restore-check
```

- [ ] **Step 2: Delete the script**

Run:
```bash
git rm examples/disaster-recovery/scripts/restore-check.sh
rg -n "restore-check\\.sh" examples/disaster-recovery || echo "no references"
```
Expected: `no references`

- [ ] **Step 3: Verify recipe parses**

Run: `devbox run -- just --justfile examples/disaster-recovery/justfile --dry-run restore-check`
Expected: prints `dr-restore-check` wait + logs, no `restore-check.sh`.

- [ ] **Step 4: Commit**

```bash
git add examples/disaster-recovery/justfile examples/disaster-recovery/scripts
git commit -m "refactor(dr): restore-check as a Job + thin recipe"
```

---

### Task 6: Convert `provision` (and `destroy`) and delete their scripts

**Files:**
- Modify: `examples/disaster-recovery/justfile` (add S3 `just` variables; `[private] provision role`; `provision-source`/`provision-recovery`; `destroy` recipe)
- Delete: `examples/disaster-recovery/scripts/provision.sh`
- Delete: `examples/disaster-recovery/scripts/wait-argo-healthy.sh`
- Modify: `examples/disaster-recovery/tests/isolation.sh` (provision/wait assertions)

**Interfaces:**
- Consumes: nothing from earlier tasks except `manifests`/`run_id` placement conventions.
- Produces: `[private] provision role` runs the 5-step sequence; public `provision-source`/`provision-recovery` call it. `destroy` uses the same `just` S3 variables.

- [ ] **Step 1: Add shared Terraform arguments as `just` variables**

```make
dr_root := justfile_directory()
s3_endpoint := "http://host.k3d.internal:" + env_var_or_default("GARAGE_S3_PORT", "19091")
s3_dest := "s3://" + env_var_or_default("S3_BUCKET", "cnpg") + "/cluster/postgresql"
tf_s3_vars := "-var=postgresql_backup_s3_endpoint=" + s3_endpoint \
  + " -var=postgresql_backup_s3_bucket=" + env_var_or_default("S3_BUCKET", "cnpg") \
  + " -var=postgresql_backup_s3_destination_path=" + s3_dest
export TF_VAR_postgresql_backup_s3_access_key := env_var_or_default("GARAGE_DEFAULT_ACCESS_KEY", env_var_or_default("AWS_ACCESS_KEY_ID", ""))
export TF_VAR_postgresql_backup_s3_secret_key := env_var_or_default("GARAGE_DEFAULT_SECRET_KEY", env_var_or_default("AWS_SECRET_ACCESS_KEY", ""))
```

- [ ] **Step 2: Write the `provision` recipe**

```make
[private]
provision role:
    #!/usr/bin/env bash
    set -euo pipefail
    case "{{role}}" in source|recovery) ;; *) echo "role must be source or recovery" >&2; exit 1 ;; esac
    export KUBECONFIG="{{ if role == "source" { source_kubeconfig } else { recovery_kubeconfig } }}"
    export KUBE_CONFIG_PATH="$KUBECONFIG"
    target="-target=module.k8s_{{role}}"
    terraform -chdir={{quote(justfile_directory())}} init -input=false
    terraform -chdir={{quote(justfile_directory())}} workspace select default
    state="$(terraform -chdir={{quote(justfile_directory())}} state list 2>/dev/null || true)"
    if ! grep -qxF "module.k8s_{{role}}.kubernetes_manifest.argocd_root[0]" <<<"$state"; then
      terraform -chdir={{quote(justfile_directory())}} apply -auto-approve "$target" {{tf_s3_vars}} \
        -var='argocd_root_app_enabled=false' -var='cloudnative_pg_enabled=false'
      terraform -chdir={{quote(justfile_directory())}} apply -auto-approve "$target" {{tf_s3_vars}} \
        -var='argocd_root_app_enabled=true' -var='cloudnative_pg_enabled=false'
    fi
    kubectl wait -n argocd --for=jsonpath='{.status.health.status}'=Healthy application/platform-cnpg-operator --timeout=20m
    kubectl wait --for=condition=Established crd/clusters.postgresql.cnpg.io --timeout=10m
    kubectl -n cnpg-system rollout status deploy/cnpg-controller-manager --timeout=10m
    terraform -chdir={{quote(justfile_directory())}} apply -auto-approve "$target" {{tf_s3_vars}}
    kubectl wait -n postgresql --for=condition=Ready cluster.postgresql.cnpg.io/postgresql --timeout=20m
```

- [ ] **Step 3: Point the public recipes at it**

```make
[group('dr')]
provision-source: (provision "source")

[group('dr')]
provision-recovery: (provision "recovery")
```

- [ ] **Step 4: Rewrite the `destroy` recipe to drop `source common.sh`**

Replace `source {{quote(scripts + "/common.sh")}}` and the local `dest`/`endpoint`/`tf_vars` block with `{{dr_root}}` / `{{tf_s3_vars}}`, keeping the `plan -destroy` review before `apply -destroy`.

- [ ] **Step 5: Delete the scripts and update isolation assertions**

```bash
git rm examples/disaster-recovery/scripts/provision.sh examples/disaster-recovery/scripts/wait-argo-healthy.sh
rg -n "provision\\.sh|wait-argo-healthy\\.sh" examples/disaster-recovery || echo "no references"
```
Expected: `no references`. In `tests/isolation.sh`, remove the `$prov` / `$wait_argo` grep blocks and the `-target`/`TF_VAR`/`argocd app wait root` assertions that pointed at `provision.sh` (Tasks 8–9 own the full trim, but the ones referencing the deleted files must go now).

- [ ] **Step 6: Verify recipes parse**

Run:
```bash
devbox run -- just --justfile examples/disaster-recovery/justfile --dry-run provision-source
devbox run -- just --justfile examples/disaster-recovery/justfile --dry-run destroy-source
```
Expected: both print; `provision-source` shows `-target=module.k8s_source`; neither references a deleted script.

- [ ] **Step 7: Commit**

```bash
git add examples/disaster-recovery/justfile examples/disaster-recovery/tests/isolation.sh examples/disaster-recovery/scripts
git commit -m "refactor(dr): provision/destroy as thin terraform recipes"
```

---

### Task 7: Remove the last script, unused output, and stale comments

**Files:**
- Delete: `examples/disaster-recovery/scripts/common.sh`
- Delete: `examples/disaster-recovery/scripts/` (now empty)
- Delete: `examples/disaster-recovery/outputs.tf`
- Modify: `examples/disaster-recovery/main.tf` (`scripts/` comments)
- Modify: `examples/disaster-recovery/providers.tf` (`scripts/` comment)
- Modify: `terraform/postgresql.tf:263` (stale `ensure-cnpg-operator.sh` comment)
- Modify: `examples/disaster-recovery/.gitignore` (drop `.run-id`)

**Interfaces:**
- Produces: no `scripts/` directory; `outputs.tf` gone; no comments naming deleted scripts.

- [ ] **Step 1: Delete and clean**

```bash
git rm examples/disaster-recovery/scripts/common.sh
git rm examples/disaster-recovery/outputs.tf
rmdir examples/disaster-recovery/scripts 2>/dev/null || true
```

- [ ] **Step 2: Fix stale comments**

Run: `rg -n "scripts/" examples/disaster-recovery/main.tf examples/disaster-recovery/providers.tf terraform/postgresql.tf`
Rewrite only the DR/`ensure-cnpg-operator.sh` references to describe the Terraform/Argo sequence. Leave `scripts/check-gha-runners.sh` (repo-root, still exists). Remove the `.run-id` line from `.gitignore`.

- [ ] **Step 3: Verify**

Run:
```bash
rg -n "scripts/(common|marker|backup-now|provision|restore-check|wait-argo-healthy)" examples/disaster-recovery || echo "no live references"
devbox run -- just --list --justfile examples/disaster-recovery/justfile
```
Expected: `no live references`; recipe list unchanged (`k3d-up-source … restore-check … destroy-all … ci-e2e`).

- [ ] **Step 4: Commit**

```bash
git add -A examples/disaster-recovery terraform/postgresql.tf
git commit -m "chore(dr): drop scripts/, outputs.tf, stale comments"
```

---

### Task 8: Update the CI workflow

**Files:**
- Modify: `.github/workflows/dr-test.yaml`

**Interfaces:**
- Consumes: run-id via env (Task 3).
- Produces: workflow sets `DR_RUN_ID` once; no `DR_RUN_ID_FILE` / `ARGOCD_TARGET_REVISION`.

- [ ] **Step 1: Edit `env:`**

Remove `DR_RUN_ID_FILE` and `ARGOCD_TARGET_REVISION`; add:

```yaml
      DR_RUN_ID: dr-${{ github.run_id }}-${{ github.run_attempt }}
```

- [ ] **Step 2: Verify**

Run:
```bash
rg -n "DR_RUN_ID|ARGOCD_TARGET_REVISION|DR_RUN_ID_FILE" .github/workflows/dr-test.yaml
```
Expected: only the new `DR_RUN_ID` line and the guard step's `ARGOCD_TARGET_REVISION`-free content. The lazy-provider guard step (the `terraform plan -target=module.k8s_source -refresh=false`) stays.

- [ ] **Step 3: Commit**

```bash
git add .github/workflows/dr-test.yaml
git commit -m "ci(dr): one DR_RUN_ID; drop runtime-repin plumbing"
```

---

### Task 9: Trim `tests/isolation.sh`

**Files:**
- Modify: `examples/disaster-recovery/tests/isolation.sh`

**Interfaces:**
- Consumes: all prior tasks (files now in their final shape).
- Produces: isolation checks with no `.sh`-path greps and no repin assertions.

- [ ] **Step 1: Remove archaeology and repin assertions**

Delete: every `$prov` / `$wait_argo` / `scripts/*.sh` grep; `Waiting for ApplicationSet/homelab`, `ApplicationSet/homelab missing after wait`, `argocd app wait root`, `pin_applicationset hermes-roster`; `ensure-cnpg-operator.sh`, `object-store-up.sh`, `destroy.sh`, `k3d-create.sh`, MinIO/Seaweed greps; `DR_NO_TAILSCAN`/`DR_TF_ENV` checks tied to the deleted scripts. Keep: fixed cluster names, `-target=module.k8s_<role>` (now asserted on the justfile `provision` recipe), `TF_VAR_` creds, no bare apply/destroy, profile/values paths, compose/gateway env contract, and the Task 1 pin guard.

- [ ] **Step 2: Add the manifest/recipe wiring guards**

```bash
grep -Fq 'manifests/marker-job.yaml' "$jf" || fail "marker-insert must apply the manifest"
grep -Fq 'manifests/backup.yaml' "$jf" || fail "backup-now must apply the manifest"
grep -Fq 'manifests/restore-check-job.yaml' "$jf" || fail "restore-check must apply the manifest"
grep -Fq 'dr-run' "$jf" || fail "recipes must write ConfigMap/dr-run"
grep -Fq -- '--timeout=' "$jf" || fail "kubectl waits must set an explicit timeout"
```

- [ ] **Step 3: Run the suite**

Run: `devbox run -- just --justfile examples/disaster-recovery/justfile test-isolation`
Expected: PASS.

- [ ] **Step 4: Commit**

```bash
git add examples/disaster-recovery/tests/isolation.sh
git commit -m "test(dr): trim isolation checks to real wiring + pin guard"
```

---

### Task 10: Docs — README, AGENTS.md rule, ADR-033

**Files:**
- Modify: `examples/disaster-recovery/README.md`
- Modify: `AGENTS.md`
- Create: `docs/decisions/ADR-033-prefer-git-over-runtime-scripts.md`

**Interfaces:**
- Produces: the rule stated once in AGENTS.md and recorded in ADR-033; README describes manifests + committed pin.

- [ ] **Step 1: Update the README**

Replace the `scripts/` row and "scripts/ + justfile" wording; describe `manifests/` + thin recipes and the committed-pin flow (`root-app.yaml` + DR-profile `templatePatch`, revert at merge).

- [ ] **Step 2: Add the AGENTS.md rule**

Under *ArgoCD applications*, next to the `targetRevision` / field-manager note, add (linking ADR-033):

```markdown
**Prefer Git over scripts for GitOps state.** If a cluster-side GitOps value
(an Argo Application/ApplicationSet `revision`/`targetRevision`, a feature
flag, a manifest field) can be set by editing a committed file and letting
Terraform/Argo apply it, do that. Do **not** add `kubectl`/`yq`/`patch`
mutators that rewrite live objects to work around a hardcoded value. Runtime
mutation is a last resort, only when Git genuinely cannot express the value
(e.g. testing an unmerged branch), and then it must be temporary with a
documented revert. ([ADR-033](docs/decisions/ADR-033-prefer-git-over-runtime-scripts.md))
```

- [ ] **Step 3: Write ADR-033**

Context (the runtime repin in the DR harness), decision (prefer committed Git state; last-resort runtime mutation with documented revert), consequences (deterministic, no field-manager conflicts; a forgotten committed pin needs a guard), and the DR change as the worked example.

- [ ] **Step 4: Verify**

Run: `rg -n "scripts/" examples/disaster-recovery/README.md || echo "clean"`
Expected: `clean` (or only the root `scripts/check-gha-runners.sh` mention).

- [ ] **Step 5: Commit**

```bash
git add examples/disaster-recovery/README.md AGENTS.md docs/decisions/ADR-033-prefer-git-over-runtime-scripts.md
git commit -m "docs(dr): manifests+pin flow; ADR-033 prefer Git over scripts"
```

---

### Task 11: Live k3d verification

**Files:** none (verification only).

**Interfaces:**
- Consumes: the whole change.

- [ ] **Step 1: Confirm Docker/k3d**

Run: `docker info >/dev/null && k3d version`
Expected: Docker reachable and k3d present. If not, **stop** and report that the required live verify cannot run.

- [ ] **Step 2: Run the end-to-end proof**

Run: `devbox run -- just --justfile examples/disaster-recovery/justfile ci-e2e`
Expected: `provision-source` → `marker-insert` → `backup-now` → `provision-recovery` → `restore-check` all succeed; `restore-check` logs `restore_match=yes run_id=…`.

- [ ] **Step 3: Prove a re-run is not a false green**

Run `just marker-insert` then `just backup-now` again (fresh `DR_RUN_ID` export), and confirm the Job re-executed and the Backup phase reached `completed` again (not an instant success).
Expected: new Job created; new `dr-backup` completes.

- [ ] **Step 4: Record evidence**

Capture the commands + outcomes in the PR (no secrets). Note the recovery app-auth behavior observed (confirms the Review Focus item).

- [ ] **Step 5: Teardown and commit any doc fixups**

```bash
devbox run -- just --justfile examples/disaster-recovery/justfile destroy-all || true
git add -A && git commit -m "test(dr): live k3d evidence notes" || true
```

---

## Self-Review

- **Spec coverage:** manifests (Task 2), marker/backup/restore recipes (3–5), provision/destroy + waits (6), script/outputs/comment removal (7), workflow (8), isolation trim (9), README/AGENTS/ADR-033 (10), live verify (11), committed pin + guard (1). All spec sections mapped.
- **Type consistency:** Job names `dr-marker`/`dr-restore-check`, Backup `dr-backup`, ConfigMap `dr-run`/key `run_id`, `module.k8s_<role>.kubernetes_manifest.argocd_root[0]`, `manifests` and `run_id`/`tf_s3_vars` variables are used identically across tasks.
- **Review Focus:** recovery auth (5, 11), re-run false green (3–5 delete-before-apply, 11 re-run), run-id divergence (3, 8), wait timeout (3–6), forgotten revert (1).
