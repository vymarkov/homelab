# DR harness: one root, two `module.k8s` instances, `-target` sequencing

**Status:** draft — awaiting user review
**Date:** 2026-11-14
**Scope:** `examples/disaster-recovery/` (Terraform root, providers, scripts, Just, CI, isolation tests)
**Supersedes (state model):** dual Terraform workspaces in
[2026-11-11-dr-flatten-module-k8s-workspaces-design.md](./2026-11-11-dr-flatten-module-k8s-workspaces-design.md).
That doc listed “Sharing one Terraform state across clusters without workspaces” as
out of scope; this change adopts it.
**Keeps (Cluster ownership):** [2026-11-14-dr-tf-owned-cnpg-recovery-design.md](./2026-11-14-dr-tf-owned-cnpg-recovery-design.md)
— Terraform still owns the CNPG Cluster on both clusters; recovery selected only by TF vars.
**Related:** [2026-11-13-dr-no-tailscale-design.md](./2026-11-13-dr-no-tailscale-design.md) (offline profile, unchanged).

## Intent

Simplify the DR run flow. Today the harness uses one `module "k8s"` plus two Terraform
**workspaces** (`source` / `recovery`), each with its own state dir, and the Justfile
exports a matching `KUBECONFIG`/`KUBE_CONFIG_PATH` before every `terraform` command.

Change to **one root config that declares both clusters as two `module "k8s"` instances**
in a single local state, with the kubeconfig paths provided as **hardcoded values** in
aliased providers. Sequence the two clusters with `terraform apply -target`:

1. `terraform apply -target=module.k8s_source` — source cluster, CNPG `standalone` + backups → host Garage
2. marker + `Backup` → Garage
3. `terraform apply -target=module.k8s_recovery` — recovery cluster, CNPG `mode: recovery` from Garage
4. restore-check

## Non-goals

- Prod: stays single default provider, Argo-owned Cluster (`cloudnative_pg_enabled=false`). No change to `terraform/`.
- Changing CNPG ownership on DR (TF Cluster stays, per 11-14 doc).
- Re-adding Tailscale / OIDC to the DR offline path.
- Two root directories (Approach B) — rejected in favor of one root.
- Auto-detecting backup existence inside Terraform.
- Replacing the host Compose Garage.

## Decisions

| Choice | Decision |
| --- | --- |
| Layout | One root `examples/disaster-recovery/`, two `module "k8s"` instances (`k8s_source`, `k8s_recovery`) |
| State | Single local state (`terraform.tfstate`); Terraform workspaces dropped |
| Providers | Aliased `kubernetes` + `helm` per cluster; no default `kubernetes`/`helm` in this root |
| Kubeconfig paths | Hardcoded literals: `${path.module}/../../kubeconfig-k3d-dr-source` and `.../kubeconfig-k3d-dr-recovery` |
| Sequencing | `terraform apply -target=module.k8s_source` then `-target=module.k8s_recovery` |
| Role config | Literal per-module inputs: source `postgresql_backup_enabled=true` / restore `false`; recovery backup `false` / `postgresql_restore_from_object_store=true` |
| S3 creds | From the committed Garage `.env` via `TF_VAR_postgresql_backup_s3_*` env (not `-var`) so keys stay out of CLI args/logs; both modules receive the same values |
| `env` | Distinct literal per module (e.g. `k3ddrsrc` / `k3ddrrec`) so MagicDNS/name locals never collide |
| CI cluster names | Fixed (`k3d-dr-source` / `k3d-dr-recovery`); CI concurrency group made **global** (one DR run at a time) |
| State workspace | Every entry point (`provision.sh`, `destroy`, `just test-isolation`, CI) forces `terraform workspace select default` (or uses a fresh working dir) so the local backend writes `terraform.tfstate`, not a leftover `terraform.tfstate.d/<old-ws>/` |
| `mailpit.tf` | **Delete** from the DR root; drop the `mailpit_enabled` root var + the `-var='mailpit_enabled=false'` in `provision.sh` (DR is offline, never uses it) |
| CI cancellation | Global concurrency group + `cancel-in-progress: false`; add a pre-run cleanup of fixed-name clusters/kubeconfigs |

## Architecture

```text
examples/disaster-recovery/            # single TF root, local state, no workspaces
  provider kubernetes.source  ── config_path=kubeconfig-k3d-dr-source
  provider helm.source        ── config_path=kubeconfig-k3d-dr-source
  provider kubernetes.recovery ─ config_path=kubeconfig-k3d-dr-recovery
  provider helm.recovery       ─ config_path=kubeconfig-k3d-dr-recovery
  module.k8s_source  (providers = { kubernetes = kubernetes.source,  helm = helm.source })
  module.k8s_recovery(providers = { kubernetes = kubernetes.recovery, helm = helm.recovery })

  source k3d                    host Garage :19091         recovery k3d
  ─────────                     ─────────────────         ────────────
  TF Cluster mode=standalone    s3://cnpg/…/postgresql    TF Cluster mode=recovery
  Argo: operator only           (backups + WAL)            Argo: operator only
```

## Feasibility (spike evidence)

Two throwaway spikes (`/tmp`, not committed) confirmed the two assumptions Approach A rests on:

- **Two module instances + passed aliases work.** A child module that declares its own
  `provider` blocks (like `terraform/providers.tf`) can be instantiated twice and receive
  `providers = { <name> = <alias> }` for a subset of providers; the rest configure
  themselves. `terraform validate` passes and `terraform plan` plans resources for both
  instances. Only a deprecation *warning* about empty “proxy” provider blocks in child
  modules is emitted — already the case for `examples/complete` today.
- **`-target` configures providers lazily.** With `kubernetes.recovery` pointing at a
  **missing** kubeconfig, `terraform plan -target=module.source` still succeeded — the
  untargeted cluster's provider is never configured. So the recovery k3d cluster can be
  created *after* the source backup, matching the intended narrative.

Both must be re-verified against the real `terraform/` module during implement.

## Components

### `providers.tf`

- Declare `helm` in `required_providers` (version `3.1.1`, matching `terraform/`).
- Pin `kubernetes ~> 2.35` and `helm 3.1.1` to match `terraform/providers.tf` **exactly**
  (the child module declares both; a mismatch fails with a provider-version conflict).
- Add four provider blocks: `kubernetes`/`helm` each with `alias = "source"` and
  `alias = "recovery"`, `config_path` set to the hardcoded literal paths.
- Keep `provider "sops" {}` (root data source only).
- After editing, run `terraform init` and commit the updated
  `examples/disaster-recovery/.terraform.lock.hcl`. It **is tracked** (the local
  `.gitignore` lists it, but git already tracks it), so adding `helm` changes it — do not
  leave the lock file stale, or local and CI resolve different provider builds.

### `main.tf`

- Remove `locals.dr`, `local._ws`, and `check "dr_workspace"`.
- Two `module "k8s_source"` / `module "k8s_recovery"` blocks, `source = "../../terraform"`,
  each with `providers = { kubernetes = kubernetes.<alias>, helm = helm.<alias> }`.
- Role-specific literals per module (table above); everything else (secrets, tokens,
  flags to turn Tailscale/OIDC/Coder/Backstage/Mailpit off) copied as today.
- Root `data "sops_file"` stays; shared by both modules.

### `coredns_custom` (root resource today)

- DR is offline (`tailscale_dnsconfig_enabled=false`), so this Tailscale-only ConfigMap is
  **removed** from the DR root. With no default `kubernetes` provider, leaving it would
  force a default provider config. (If ever needed, it becomes two aliased resources.)

### `mailpit.tf` (root file today) — DELETE

- `mailpit.tf` is a root file whose top-level `locals` always reference
  `module.k8s.platform_system_namespace` / `module.k8s.pocket_id_namespace` and whose
  resources use the implicit default `kubernetes` provider. Renaming the module and
  dropping the default provider breaks it at parse time regardless of `mailpit_enabled`.
- DR always applies `-var=mailpit_enabled=false` and is offline (no OIDC/OTP), so Mailpit
  is dead weight here. **Delete `mailpit.tf`**, remove the `mailpit_enabled` root var, and
  drop the `-var='mailpit_enabled=false'` from `provision.sh`.

### Root outputs

- `argocd_admin_password_source` = `module.k8s_source.argocd_admin_password`, **`sensitive = true`**
- `argocd_admin_password_recovery` = `module.k8s_recovery.argocd_admin_password`, **`sensitive = true`**
- The module output is already `sensitive = true`; a root output that references it and
  omits the flag fails `plan`/`apply` with `Error: Output refers to sensitive values`
  (and `terraform validate` does **not** catch it — see isolation note).
- `provision.sh` reads **only** the role-matching output (`argocd_admin_password_<role>`).
  A root output for a module that has not been applied yet is absent from state, so
  `terraform output -raw <other>` errors ("could not be found in the state file") — never
  run a bare `terraform output`.

### `provision.sh`

- **Every `terraform apply`/`plan` carries `-target=module.k8s_<role>`.** There is no bare
  apply anywhere in scripts, Just, or CI (see risk controls).
- Drop `terraform workspace select/new`; instead force `terraform workspace select default`
  once at entry so the local backend writes `terraform.tfstate`.
- Staged applies become targeted per cluster: e.g. `apply -target=module.k8s_source`
  (greenfield: `argocd_root_app_enabled=false` first, then root, then full — same
  chicken-egg sequence, now with `-target`), then the same for `module.k8s_recovery`.
- `cloudnative_pg_enabled` staging: keep one root var; pass `-var=cloudnative_pg_enabled=false`
  on the first targeted pass and `true` after the operator CRD exists. Because only one
  module is targeted per pass, the global var is safe.
- Restore vars become literal module inputs; `provision.sh` no longer passes
  `-var=postgresql_restore_*` or `-var=env=`.
- **S3 creds move from `-var=` CLI args to `TF_VAR_postgresql_backup_s3_*` env vars**
  (`set -a` already sources the committed Garage `.env`), so access/secret keys never
  appear in process args or CI logs. Non-secret values (bucket, destination path) may stay
  as `-var`. Secrets still land in state (expected); state stays uncommitted.
- Note in README: a **full** `terraform plan` (no `-target`) needs **both** kubeconfigs;
  only targeted plans get the lazy-provider benefit.

### Justfile

- `provision-source` / `provision-recovery` still export `KUBECONFIG` (the `kubectl`-based
  scripts need it) and call `provision.sh source|recovery`; Terraform itself no longer needs
  the env because paths are hardcoded.
- `k3d-up-source` / `k3d-up-recovery`, `marker-insert`, `backup-now`, `restore-check`,
  `ci-e2e` order unchanged.
- `destroy` recipe: for each role, run `terraform plan -destroy -target=module.k8s_recovery`
  (then `module.k8s_source`) and **log the full "will be destroyed" list** before running
  `apply -destroy`. `-auto-approve` is acceptable here **only** because this is a
  disposable, non-production harness — state that explicitly in the recipe comment.
  Destroy recovery before source (lazy provider config ⇒ each only needs its own kubeconfig).
  Note that destroying `module.k8s_recovery` leaves root output
  `argocd_admin_password_recovery` null while `data.sops_file` remains.

### CI (`.github/workflows/dr-test.yaml`)

- Drop per-run `DR_*_CLUSTER` / `DR_*_KUBECONFIG` overrides (they must match the hardcoded
  literals); use the Justfile defaults.
- Change `concurrency.group` to a single global value so only one DR run uses the fixed
  cluster names/kubeconfig paths at a time.
- Set `cancel-in-progress: false` on the global group so a new push queues behind the
  running 90-minute DR run instead of cancelling it.
- Add a pre-run cleanup step that deletes fixed-name `k3d-dr-source`/`k3d-dr-recovery`
  clusters, their kubeconfigs, and the local state before provisioning (recover from a
  crashed/partial prior run).
- Add a **lazy-provider regression guard**: after `k3d up source` and before `k3d up
  recovery`, run `terraform plan -target=module.k8s_source` and fail the job if it errors.
  This locks in the behavior the whole flow depends on (an absent recovery kubeconfig must
  not be configured), so a future Terraform change is caught in CI rather than in a live run.
- Steps otherwise unchanged.

### Isolation tests (`tests/isolation.sh`)

- Replace assertions on `locals.dr`, `check "dr_workspace"`, workspace maps, and
  `terraform workspace` usage with assertions on: two `module "k8s_*"` blocks, aliased
  `kubernetes`/`helm` providers with hardcoded `config_path`, no `terraform.workspace`
  reference, `-target=module.k8s_*` in `provision.sh`, per-role literals, targeted destroy.
- Add guards: **fail if any untargeted `terraform apply`/`destroy` appears** in
  `scripts/`, the justfile, or `dr-test.yaml`; assert the destroy recipe runs
  `plan -destroy` before `apply -destroy`; assert S3 creds use `TF_VAR_postgresql_backup_s3_*`
  (not `-var=…access_key`); assert the DR root `required_providers` declares `helm 3.1.1`.
- Keep existing guards (no `ensure-cnpg-operator.sh`, offline defaults, Garage port pin,
  no `github_actions_runners_enabled`, etc.).
- **`terraform validate` is necessary but not sufficient.** It reports success for a
  non-sensitive root output that references a sensitive module output, which then fails at
  `plan`/`apply`. The CI `plan -target=module.k8s_source` guard is what catches this class;
  do not treat a green `validate` as proof.

## Failure modes

| Failure | Expected behavior |
| --- | --- |
| Bare `terraform apply` (no `-target`) | Applies both clusters concurrently; recovery may start before the backup exists. Unsupported — scripts always target. Documented in README. |
| One cluster's kubeconfig missing | Only breaks commands that configure its provider. `-target` on the other cluster still works (spike-proven). |
| Leftover workspace state (`.terraform.tfstate.d/*`) | Ignored by the new single state. Destroy old clusters / re-provision; note in README. |
| `terraform destroy` without `-target` | Would target both; Just/CI use targeted destroys. |
| Mismatched hardcoded path vs Justfile kubeconfig | Prevented by using the same literal defaults; CI stops overriding. |

**Note on the run-id prefix.** `common.sh` `storage_prefix` yields `k3d-dr-<run-id>`, used by
`backup-now.sh` only to *count* objects for evidence. The CNPG backup/restore
`destinationPath` is `s3://<bucket>/cluster/postgresql` (set by `provision.sh`), which is
what recovery reads. The two are independent today and stay independent here; the run-id
prefix is not part of the restore path.

## State migration & blast radius

- **No `moved` is possible.** `moved` cannot cross state files/backends, and the old
  harness used per-workspace states (`.terraform.tfstate.d/source|recovery`). The new
  single state cannot adopt them. Migration = destroy the old clusters, delete the stale
  `.terraform.tfstate.d/` dirs, and re-provision. Document in README.
- **Single local state, no locking.** One `terraform.tfstate` now holds both clusters. This
  is acceptable for a disposable example (Terraform skill decision matrix: "development/
  testing — combined state OK"), but the harness is **single-operator**: do not run two
  applies concurrently. CI serializes via the global concurrency group; state and
  kubeconfigs stay gitignored (root `.gitignore` covers `*.tfstate`, `kubeconfig-k3d-dr-*`).

## Risk controls (from Terraform review)

| Risk | Control |
| --- | --- |
| `-target` load-bearing; bare apply unsafe | Scripts/Just/CI are the only entry point; isolation test fails on any untargeted apply/destroy |
| Destroy cascade / no review | `plan -destroy` + logged "will be destroyed" list before `apply -destroy`; `-auto-approve` justified as non-prod only |
| Identity churn on refactor | Old workspace states destroyed + `.terraform.tfstate.d/` deleted; no `moved` attempted |
| Local state corruption | Single-operator; CI global concurrency; state gitignored |
| CI / provider drift | Lock file re-init + commit; `helm`/`kubernetes` versions pinned to `terraform/` |
| Secret exposure via CLI | S3 creds via `TF_VAR_*` env, not `-var` |
| Lazy-provider behavior regressing | CI plans `-target=module.k8s_source` with the recovery kubeconfig absent |
| Sensitive-output misconfig (validate misses it) | Root outputs marked `sensitive = true`; CI `plan -target` is the real guard |

## Open items

None — both review questions resolved (delete `mailpit.tf`; CI global group with
`cancel-in-progress: false` + pre-run cleanup).

## Acceptance

1. `terraform validate` passes; `terraform plan -target=module.k8s_source` works with the
   recovery kubeconfig absent (re-verified against the real module **and** wired as a CI
   regression guard).
2. Source: `just k3d-up-source` → `just provision-source` → Cluster `standalone` Ready,
   marker inserted, `Backup` Completed, objects present at the configured destination path
   `s3://<bucket>/cluster/postgresql` (the `backup-now.sh` `k3d-dr-<run-id>/` listing is a
   separate evidence counter and is **not** the CNPG destination path — see note below).
3. Recovery: `just k3d-up-recovery` → `just provision-recovery` → Cluster `mode: recovery`
   Ready from the same object store.
4. `just restore-check` matches source row-count/md5; source untouched.
5. `just test-isolation` green.
6. Live `just ci-e2e` green with evidence recorded in the PR.

## Out of scope / follow-ups

- Prod changes; `terraform/` module internals.
- ADR/spec text updates for the state-model reversal (docs only).
- Deleting now-unused workspace state dirs from developer machines (manual).
- Optional: a future data source that asserts the backup object exists so a bare `apply`
  could be safe.

## Verification

- Spikes above (done, throwaway).
- `terraform fmt` / `validate` on touched `.tf`.
- Isolation shell asserts.
- Live `just ci-e2e` on k3d with host Garage (required before calling implement done).
