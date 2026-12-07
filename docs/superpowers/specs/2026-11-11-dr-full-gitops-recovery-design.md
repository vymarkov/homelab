# DR harness: full GitOps recovery (core cluster settings)

**Date:** 2026-11-11  
**Status:** Approved  
**Scope:** `examples/disaster-recovery/` (+ minimal `terraform/` / Argo
overlay hooks if required for host S3 + restore)

## Goal

Prove **full platform recovery** on two local k3d clusters: source and
recovery both look like the **core cluster** (`examples/complete` + Argo
`features.k3d` profile). Success = Argo apps **Synced/Healthy** on recovery
after CNPG is restored from object store. CNPG operator comes from Argo —
delete `scripts/ensure-cnpg-operator.sh`.

## Non-goals

- ARC / GitHub Actions runners on DR (keep opt-in; shared name
  `gha-runners`)
- Enabling Argo `platform-sops-secrets-operator` (Terraform owns that Helm
  release)
- Dual-owning CNPG Cluster (TF `cloudnative_pg_enabled` must stay **false**
  when Argo owns `platform-cnpg-cluster-helm`)
- HTTP/UI smoke beyond Synced/Healthy (success bar is GitOps up, not
  Playwright)
- Testing source-storage loss (object store remains on the worker host)
- Prod backup enablement or Neon `terraform/` against k3d

## Decisions

- **Roster:** Match **core cluster**: same TF enables and Argo k3d profile
  as `examples/complete`.
- **Avoid:** ARC runners; Argo SOPS operator entry; TF CNPG Cluster Helm.
- **Object store:** Keep **host Compose Garage**; CNPG must reach
  `host.k3d.internal` (not only in-cluster Garage, which dies with source).
- **Secrets:** Same class as complete: SOPS/`secrets.enc.yaml`, Argo GitHub
  token, Tailscale OAuth, age key — DR CI may use SOPS/Tailscale.
- **Operator:** Argo `platform-cnpg-operator` only; remove
  `ensure-cnpg-operator.sh`.
- **Workspaces:** Dual Terraform workspaces `source` / `recovery` under
  `examples/disaster-recovery/`.
- **Success:** Relevant Argo apps Synced/Healthy on recovery after
  object-store restore.

## Enable set (core cluster)

Terraform (as in complete): Argo CD (+ UI) + root Application, SOPS Secrets
Operator + age key, Tailscale operator, in-cluster Garage
(`object_storage_enabled`), CNPG backup Secret wiring, Pocket ID OIDC,
Coder, Backstage, One-Time Secret, Hermes, Verdaccio, Mailpit, cursor
self-hosted agents when complete has them on.
`cloudnative_pg_enabled = false`.

Argo profile **`k3d`**: same ApplicationSet roster as complete (CNPG
operator + cluster + ScheduledBackup path, Pocket ID, Coder, Homepage,
Backstage, Atuin, Verdaccio, OTS, Reloader, etc.).

## Avoid set

- `platform-gha-runner-scale-set-controller` /
  `self-hosted-github-runners` (unless explicitly opted in later)
- Argo `platform-sops-secrets-operator` (`enabled: "false"` forever while
  TF owns it)
- TF `helm_release.postgresql_cluster` on DR workspaces

## Architecture

```text
  [worker host]
    compose Garage (:19091 → 3900)
      ← shared object store (survives cluster wipe)
         ^
         | host.k3d.internal
  +------+------------------+
  | k3d-dr-source           |  workspace source ≈ complete
  | Argo + features.k3d     |  CNPG backups → host Garage
  | TF: secrets, Garage ns, |  (endpoint override vs in-cluster-only)
  |     Tailscale, SOPS, …  |
  +-------------------------+
           backup
             |
  +------+------------------+
  | k3d-dr-recovery         |  workspace recovery ≈ complete
  | Argo + features.k3d     |  CNPG bootstrap from object store
  | then apps Synced/Healthy|
  +-------------------------+
```

## CNPG restore vs GitOps Cluster

Argo `platform-cnpg-cluster-helm` values default to **initdb**. Recovery
must bootstrap from object store without dual-owning the Cluster.

**Chosen approach:** GitOps-only Cluster on both workspaces
(`cloudnative_pg_enabled = false`).

- **Source:** Argo profile `k3d` (or DR source overlay) — backups to
  **host** Garage (`host.k3d.internal`), not only in-cluster Garage.
- **Recovery:** separate Argo features profile (e.g. `dr-recovery`) that
  layers CNPG chart **`mode: recovery` / `method: object_store`** with the
  same host Garage endpoint, destination path, and `clusterName` /
  `serverName` as the source backup. Extend `argocd_features_profile`
  validation to allow that profile name.
- Never enable TF `helm_release.postgresql_cluster` on either DR
  workspace.

Host Garage keys still flow through Terraform Secret
`postgresql-s3-backup` (and recovery S3 creds as the chart expects), same
ADR-005-compatible pattern as complete.

## Sequencing

1. Host Garage `gen-env` + `compose up --wait garage` + `garage-init`
2. `k3d-up-source` → provision source like complete (greenfield CRD
   sequencing if needed) → wait Synced/Healthy → marker + backup
3. `k3d-up-recovery` → provision recovery like complete + restore from
   object store → wait Synced/Healthy → restore-check / evidence
4. CI teardown: unique k3d names + Compose `down -v` only

## CI / secrets

`.github/workflows/dr-test.yaml` may use repository secrets already used
for complete-style applies (`SOPS_AGE_KEY`, Argo GitHub token, Tailscale
OAuth, etc.). Isolation tests must stop asserting “no SOPS / no Tailscale”
once this lands. Prefer committed encrypted secrets pattern like
`examples/complete/secrets.enc.yaml` (DR may reuse or symlink that file —
plan decides; do not invent a second plaintext secret store).

## Testing

- Isolation: no `ensure-cnpg-operator.sh`; Argo/root enabled for DR;
  `cloudnative_pg_enabled` false in DR maps; ARC still off; host Garage
  compose wiring retained
- Live: `ci-e2e` on `gha-runners` — source Healthy → backup → recovery
  Healthy after restore
- Evidence: commands + Synced/Healthy summary in CI logs (no secrets)

## Out of scope follow-ups

- Progressive sync / wave ordering fixes beyond what complete already has
- Prod Neon DR
- Playwright UI checks (separate docs/testing path)
