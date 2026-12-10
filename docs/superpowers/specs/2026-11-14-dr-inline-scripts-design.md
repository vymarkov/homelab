# DR harness: replace scripts with manifests + thin just recipes

Date: 2026-11-14
Status: draft for approval

## Intent

Delete `examples/disaster-recovery/scripts/` and the bash logic with it — no
helper functions, no `awk`/`yq`, no poll loops, no `psql`-into-pod. Achieve
the same goal (prove a CNPG backup on one k3d cluster restores onto another
via host Garage) with:

1. **Committed Kubernetes manifests** for the stateful steps (marker insert,
   backup, restore check).
2. **Thin just recipes** composed of tool-native commands (`docker compose`,
   `k3d`, `terraform`, `kubectl apply/wait/logs`, `argocd app wait`).

The same change removes the one genuinely imperative mutator — the runtime
branch repin (`pin_git_revision`) — and moves it to a committed Git pin, as
the worked example for a new rule: **prefer Git over scripts for GitOps
state.**

## Goals

- No `scripts/*.sh` and no bespoke shell logic anywhere in the harness.
- Stateful steps are declarative YAML under `examples/disaster-recovery/manifests/`.
- Recipes are short command lists; shared values are `just` variables, not
  bash functions.
- Branch pinning is committed (`argocd/root-app.yaml` + DR-profile overlay).
- Rule recorded in `AGENTS.md` and `docs/decisions/ADR-033-prefer-git-over-runtime-scripts.md`.

## Non-goals

- No change to `terraform/` module inputs in `main.tf` beyond dropping the now
  unused `outputs.tf` (its only reader was `pin_git_revision`).
- No change to prod files (`features.yaml`, `bootstrap/applicationset.yaml`).
- Not a rewrite of the Terraform dual-module/-target design.

## Constraints

- The CNPG `Cluster` is Terraform-owned but reconciled by the Argo-installed
  `platform-cnpg-operator`, so "wait for DB ready" must gate on that operator
  then the Cluster condition — expressed as `kubectl wait`/`argocd app wait`.
- `kubernetes_manifest` needs its CRD at plan time: the greenfield staged
  applies in `provision` remain (Terraform sequencing, not a script).
- `just` 1.58.0 (has `just_executable()`, `justfile()`, `shell()`).
- A committed pin can be forgotten; a guard must make a stale pin fail loudly.
- AGENTS.md requires a live k3d verification (`just ci-e2e`) before this is
  called done; if Docker/k3d is unavailable, stop and say so.

## Approaches considered

- **A — thin recipes + declarative manifests (chosen).** Deletes the scripts
  and nearly all bash; keeps cross-cluster ordering explicit in the justfile.
- **B — everything through Argo (sync-waves/hooks run the Jobs).** Purest, but
  two clusters mean two Argo instances, and source-backup-before-recovery-
  restore fights per-cluster waves. Rejected: fragile for the same result.
- **C — just relocate the `.sh` files into the justfile.** Rejected: keeps the
  bespoke logic (the thing the author wants gone).

## Design

### Manifests

New directory `examples/disaster-recovery/manifests/`:

| File | Cluster | Purpose |
| --- | --- | --- |
| `marker-job.yaml` | source | `Job`: create `dr_marker` if absent, insert one row keyed by the run id. |
| `backup.yaml` | source | CNPG `Backup` CR (barmanObjectStore). |
| `restore-check-job.yaml` | recovery | `Job`: assert the run-id row exists; exit non-zero if not. |

**Connection.** The CNPG `postgresql-app` Secret
(`terraform/postgresql.tf:213`) holds only `username`/`password` — no
connection keys — so the Jobs set the endpoint explicitly and map the secret
by key:

```yaml
env:
  - { name: PGHOST, value: postgresql-rw.postgresql.svc.cluster.local }
  - { name: PGPORT, value: "5432" }
  - { name: PGDATABASE, value: app }
  - name: PGUSER
    valueFrom: { secretKeyRef: { name: postgresql-app, key: username } }
  - name: PGPASSWORD
    valueFrom: { secretKeyRef: { name: postgresql-app, key: password } }
```

The app user owns the DB on both roles (`initdb.owner = app`; recovery
`owner = app`), so it can create/read `dr_marker`. The recovery cluster relies
on CNPG reconciling the restored `app` role to its `postgresql-app` secret;
if that ever proves flaky, the fallback is the `postgresql-superuser` Secret
(network access is on: `enableSuperuserAccess = true`). Image is pinned
(a `postgres` tag chosen at plan time; no repo reference exists yet).

**Run id** (one canonical value shared across clusters and across the separate
`just` invocations `ci-e2e`/the workflow makes) comes from the `DR_RUN_ID`
environment variable — the workflow sets it once at job level
(`dr-${{ github.run_id }}-${{ github.run_attempt }}`), `ci-e2e` exports it, and
recipes read it as a `just` variable. Each recipe writes it into a
per-cluster `ConfigMap/dr-run` in namespace `postgresql`
(`kubectl create configmap dr-run -n postgresql --from-literal=run_id="$DR_RUN_ID"
--dry-run=client -o yaml | kubectl apply -f -`); both Jobs read `RUN_ID` from
it via `env.valueFrom.configMapKeyRef`. No templating, no `.run-id` file,
no `ensure_run_id`.

**Re-runs.** Static completed Jobs/Backups make `kubectl apply` a no-op and
`kubectl wait` a false success, so each recipe deletes first
(`kubectl delete -f <manifest> --ignore-not-found`) then applies. Names are
fixed so the wait target is deterministic.

### Recipes (thin command lists)

| Recipe | Body |
| --- | --- |
| `k3d-up-source` / `k3d-up-recovery` | existing `k3d cluster create` |
| `provision-source` / `provision-recovery` | staged `terraform apply -target=module.k8s_<role>` interleaved with waits (below) |
| `marker-insert` | delete+apply `manifests/marker-job.yaml`, apply `ConfigMap/dr-run`, `kubectl wait --for=condition=complete job/dr-marker --timeout=10m` |
| `backup-now` | delete+apply `manifests/backup.yaml`, `kubectl wait --for=jsonpath='{.status.phase}'=completed backup/dr-backup --timeout=10m` |
| `restore-check` | delete+apply `manifests/restore-check-job.yaml`, apply `ConfigMap/dr-run`, wait for complete, `kubectl logs job/dr-restore-check` |
| `destroy-source` / `destroy-recovery` | existing, but the S3 `-var` args come from `just` variables, not a sourced file |
| `ci-e2e` | unchanged sequence; the `ARGOCD_TARGET_REVISION` detection block is removed |

`provision` sequence (per role, offline — no `argocd` CLI, so waits are
`kubectl`):

1. `terraform apply -target=module.k8s_<role> -var='argocd_root_app_enabled=false' -var='cloudnative_pg_enabled=false'` (install Argo CD).
2. `terraform apply … -var='argocd_root_app_enabled=true' -var='cloudnative_pg_enabled=false'` (root → AppSet → `platform-cnpg-operator`).
3. `kubectl wait --for=jsonpath='{.status.health.status}'=Healthy application/platform-cnpg-operator -n argocd --timeout=20m`; `kubectl wait --for=condition=Established crd/clusters.postgresql.cnpg.io --timeout=10m`; `kubectl -n cnpg-system rollout status deploy/cnpg-controller-manager --timeout=10m` (webhook ready).
4. `terraform apply -target=module.k8s_<role>` (full; creates the CNPG `Cluster`).
5. `kubectl wait --for=condition=Ready cluster.postgresql.cnpg.io/postgresql -n postgresql --timeout=20m`.

Every `kubectl wait` carries an explicit `--timeout` (the default 30s is far
too short).

Shared Terraform arguments (`endpoint`, bucket, destination path, creds) become
`just` variables used by both `provision` and `destroy`, removing the current
copy in `scripts/provision.sh` and the justfile's `destroy` recipe.

### Branch pinning: commit, don't repin

`pin_git_revision` and `wait_root_app_synced_healthy` are deleted.

- `argocd/root-app.yaml`: `spec.source.targetRevision` = the working branch
  pre-merge, reverted to `HEAD` at merge. Terraform applies it (TF stays field
  manager — no `kubectl-patch` conflict).
- `argocd/profiles/disaster-recovery-test/kustomization.yaml`: add a patch that
  rewrites the ApplicationSet `templatePatch` `targetRevision: HEAD` to the
  branch (the generator-revision ops already exist). This is what a root-only
  pin misses: `bootstrap/applicationset.yaml` hardcodes `targetRevision: HEAD`
  for the generated apps' sources.
- Guard: `tests/isolation.sh` reads the current branch (`git rev-parse
  --abbrev-ref HEAD`, falling back to `GITHUB_REF_NAME`). On `master` it
  requires `root-app.yaml` `targetRevision == HEAD`; on any other branch it
  requires the root pin and the DR-profile generator/`templatePatch` pins to
  all name that same branch. A forgotten (or half-done) revert is a red run.

### Waits and checks kept (and dropped)

- Keep: operator Healthy + Cluster Ready (the real dependency), Backup
  `phase=completed`, Job completion.
- Drop as unnecessary: the full `ARGO_WAIT_APPS` roster (reloader/verdaccio
  are irrelevant to backup/restore), the cross-cluster count+md5 comparison,
  the target-only write, the source-untouched check, and the `amazon/aws-cli`
  object count. The restore proof becomes: the row inserted on source *before*
  backup exists on recovery *after* restore.
- Drop the `argocd` CLI port-forward login entirely (no repin to verify).

### Terraform bootstrap

`provision` keeps the staged applies above. To stay re-run safe without
`in_state` bash, one guard skips stages already applied. It must be
**role-scoped** — both modules live in one local state, so a bare
`kubernetes_manifest.argocd_root` match finds the source's root and wrongly
skips recovery. Use `module.k8s_<role>.kubernetes_manifest.argocd_root`. This
guard is the irreducible bit; the alternative is to require clean state, which
CI already enforces (`rm terraform.tfstate`).

## Liberation of decisions (my calls)

1. Stateful steps as Jobs/CR manifests, not `kubectl exec` one-liners (exec
   would need pod-name resolution, i.e. the logic we're deleting).
2. Jobs connect over `postgresql-rw` using the `postgresql-app` Secret's
   `username`/`password` keys with explicit `PGHOST`/`PGPORT`/`PGDATABASE`
   (the Secret has no connection keys). Fallback if CNPG does not reconcile
   the restored `app` role's password: the `postgresql-superuser` Secret
   (`enableSuperuserAccess = true`). Image tag pinned at plan time.
3. Run id comes from the `DR_RUN_ID` env var (workflow job env / `ci-e2e`),
   written to a per-cluster `ConfigMap/dr-run`; no `.run-id` file, no
   templating, no `ensure_run_id`.
4. Static manifests are delete-before-apply so re-runs re-execute instead of
   returning a false green.
5. No `argocd` CLI: the operator wait is
   `kubectl wait --for=jsonpath='{.status.health.status}'=Healthy application/…`.
   All waits carry explicit `--timeout`.
6. Restore proof simplified to "run-id row survives backup→restore"; the
   count+md5/target-write/source-untouched checks are dropped.
7. `ARGO_WAIT_APPS` roster replaced by waiting on `platform-cnpg-operator` +
   CRD Established + controller rollout + Cluster Ready only.
8. Staged Terraform applies kept, guarded by one **role-scoped**
   `terraform state list` check.
9. Committed branch pin (`root-app.yaml` + DR-profile `templatePatch`), with
   the branch-vs-`HEAD` `isolation.sh` stale-pin guard; `pin_git_revision`
   deleted.
10. `outputs.tf` deleted (only `pin_git_revision` read it).
11. `isolation.sh` trimmed hard: drop the `.sh`-path greps and the repin
    assertions; keep wiring guards (fixed names, `-target`, `TF_VAR_` creds, no
    bare apply/destroy, profile/values paths, gateway env) and add the pin guard.
12. `AGENTS.md` rule + `ADR-033` (both). README and stale `scripts/` comments in
    `main.tf` / `providers.tf` / `terraform/postgresql.tf` updated; the root
    `scripts/check-gha-runners.sh` mention stays.
13. Workflow sets `DR_RUN_ID` at job level; the `DR_RUN_ID_FILE`/`ARGOCD_TARGET_REVISION`
    env entries are removed, the lazy-provider guard step stays.

## Acceptance

- `scripts/` deleted; no `scripts/*.sh` references remain (root
  `scripts/check-gha-runners.sh` excepted); `pin_git_revision` and
  `outputs.tf` gone.
- Manifests exist and are applied by recipes; no bash functions/`awk`/`yq` in
  the harness; every `kubectl wait` has an explicit timeout.
- One `DR_RUN_ID` reaches both clusters' `ConfigMap/dr-run`; re-running a
  recipe re-executes its Job/Backup rather than returning a false green.
- `argocd/root-app.yaml` + DR profile carry the branch pin; `isolation.sh`
  guards a stale or half-reverted pin.
- `just --list` recipe names unchanged; each recipe passes `just --dry-run`.
- `just test-isolation` passes; `AGENTS.md` states the rule and links ADR-033.
- Live `just ci-e2e` on k3d proves
  `provision-source → marker-insert → backup-now → provision-recovery →
  restore-check`; evidence in the PR.
