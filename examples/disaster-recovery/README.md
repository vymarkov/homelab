# examples/disaster-recovery

Local k3d **full GitOps** disaster-recovery example. Same idea as
`examples/complete/` (Argo + core-cluster roster), but **one Terraform root
declares two clusters** (`module.k8s_source` + `module.k8s_recovery`) with
aliased providers at hardcoded kubeconfig paths, and host Compose Garage for
CNPG backup/restore. Local Terraform backend only (single state). Do not
`plan`/`apply` `terraform/` from a k3d worker.

| Path | What it is |
| --- | --- |
| `backend.tf` + `main.tf` + `variables.tf` + `providers.tf` | Wrapper around `terraform/` (local backend, two modules) |
| `secrets.enc.yaml` | Symlink to `examples/complete/secrets.enc.yaml` |
| `compose.yml` + committed `.env` | Host Garage S3 (test-only fixed credentials) |
| `manifests/` + this `justfile` | k3d + provision + marker/backup/restore Jobs/CRs + thin recipes |

The justfile never reads `PG_CONN_STR` / Neon.

## Clusters and Argo profile

One Terraform root, **two `module "k8s"` instances** in a single local state:

| Role | k3d name | kubeconfig (hardcoded) | CNPG Cluster (Terraform) |
| --- | --- | --- | --- |
| `source` | `k3d-dr-source` | `kubeconfig-k3d-dr-source` | `mode: standalone` + backups → host Garage |
| `recovery` | `k3d-dr-recovery` | `kubeconfig-k3d-dr-recovery` | `postgresql_restore_from_object_store=true` (`mode: recovery`) |

The kubeconfig paths are literals in `providers.tf`; the thin `just` recipes
always drive Terraform with `-target=module.k8s_<role>` — there is **no bare**
`terraform apply`/`destroy`. `-target` is required because Terraform cannot express the
runtime rule "a source backup must exist before recovery starts", and it also
lets the recovery kubeconfig be absent while planning the source. A **full**
`terraform plan` (no `-target`) needs **both** kubeconfigs.

State is a single unlocked local `terraform.tfstate`, so this harness is
**single-operator**: do not run two applies concurrently. CI serializes all DR
runs via a global concurrency group (`cancel-in-progress: false`).

Both roles use one Argo profile: **`disaster-recovery-test`**
(`argocd/profiles/disaster-recovery-test` →
`argocd/config/disaster-recovery-test.yaml`). OIDC/Tailscale apps are off;
operator / Reloader / Verdaccio stay on. Hermes ApplicationSet is deleted in
the profile. **`platform-cnpg-cluster-helm` is disabled** — the Cluster is
Terraform-owned. Operator remains Argo `platform-cnpg-operator`. TF seeds
`Secret/postgresql-s3-backup` for both roles; recovery reads it with
`secret.create=false`. ARC / GHA runners stay off. Tailscale operator defaults
**off**.

### Committed branch pin (no runtime repin)

The profile is fetched from the branch under test by a pin that lives **in Git**,
not by a script mutating the live object:

- `argocd/root-app.yaml` `spec.source.targetRevision` names the working branch
  (e.g. `refactor/examples-dr`); at merge it goes back to `HEAD`.
- The DR profile
  (`argocd/profiles/disaster-recovery-test/kustomization.yaml`) pins the
  ApplicationSet **generator** `revision` to the same branch, so the profile is
  fetched from it. The generated apps' source `targetRevision` stays `HEAD`
  (`argocd/bootstrap/applicationset.yaml` hardcodes it) — the overlay guard
  allows only the overlay path plus the generator revision pin.
- `tests/isolation.sh` guards a stale or half-reverted pin: a run on `master`
  requires `HEAD` (a branch pin must never land on master); on any other branch
  it requires root and the DR profile to agree on that same branch (the root pin
  must equal the branch under test, and the profile generator revision must name
  it). If root is `HEAD`, no branch pin may remain anywhere in the DR profile
  (half-revert guard). Pre-merge PRs against master may carry the pin until the
  merge commit reverts it. Revert both to `HEAD` at merge.

Argo fetches the **named branch** in the pin, not the local checkout or the CI
merge commit — so the synced revision is whatever that branch points at on the
remote, independent of the working tree.

## Success bar

`provision-*` waits on the Argo app `platform-cnpg-operator` Healthy, the CNPG
CRD `Established`, the controller rollout, and the CNPG `Cluster` `Ready` via
`kubectl` (offline — no `argocd` CLI or port-forward). The data proof is
`marker-insert` → `backup-now` on the source and `restore-check` on the
recovery cluster. The run id (`DR_RUN_ID`, default `dr-local`) is written to
ConfigMap `dr-run` in namespace `postgresql` on both clusters and correlates
the source marker with the recovery check; CI sets one fixed value per run.

## Native backups

CloudNativePG in-tree `barmanObjectStore` (operator `0.29.0` / cluster chart
`0.8.1`). Canonical destination path:
`s3://cnpg/cluster/postgresql`. Pin `GARAGE_S3_PORT=19091` so endpoint matches.
Isolate CI runs with unique `COMPOSE_PROJECT_NAME` (fresh Garage volumes).

## Local / CI run

Offline-only path (no Tailscale or MagicDNS; all waits use `kubectl`):

```bash
# examples/disaster-recovery/.env is committed with fixed test-only keys.
# Needs SOPS_AGE_KEY (or age keys) like examples/complete
just --justfile examples/disaster-recovery/justfile ci-e2e
```

`ci-e2e` is offline-only. `dr-test` CI runs the same steps.

Or step by step (Garage first; the profile branch pin is committed, so there is
nothing to set at run time):

```bash
docker compose -f examples/disaster-recovery/compose.yml up -d --wait garage
docker compose -f examples/disaster-recovery/compose.yml run --rm garage-init
```

Then `k3d-up-source` → `provision-source` → `marker-insert` → `backup-now` →
`k3d-up-recovery` → `provision-recovery` → `restore-check`. Each `provision-*`
runs `terraform apply -target=module.k8s_<role>` internally.

## Regression tests (no cluster)

```bash
just --justfile examples/disaster-recovery/justfile test-isolation
```

## Cleanup

Before hard-deleting k3d clusters, destroy Terraform state while the API is up
(the `destroy` recipe reviews `plan -destroy` first):

```bash
just --justfile examples/disaster-recovery/justfile destroy-all
k3d cluster delete k3d-dr-source k3d-dr-recovery
docker compose -f examples/disaster-recovery/compose.yml down -v
```

Migrating from the old **dual-workspace** harness: this is now a single state,
so `moved` blocks cannot adopt the old per-workspace states. Destroy the old
clusters, delete `examples/disaster-recovery/terraform.tfstate.d/` (and any
stale `.terraform/environment`), then re-provision.
