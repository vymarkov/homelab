# Local k3d CNPG disaster-recovery harness

> **For agentic workers:** execute inline in this private-worker run. Do not apply `terraform/` (Neon `pg` backend). Do not destroy clusters.

**Goal:** Prove native CloudNativePG backup on a fresh source k3d cluster (`just provision` once) and native `bootstrap.recovery` on a separate recovery k3d cluster.

**Architecture:** Keep the existing `examples/disaster-recovery` directory name for discoverability. All local k3d state lives under `examples/disaster-recovery/k3d-local/` with a **local** Terraform backend. Object storage is a **host Docker MinIO** on a unique port (not DigitalOcean/Hetzner/prod prefixes). Recovery installs CNPG operator + cluster chart only (Postgres restore, not full app/GitOps restore). Source object-store loss is **not** tested.

**Tech Stack:** Terraform 1.15.0 (no upgrades), k3d, Just, CNPG operator chart `0.29.0`, cluster chart `0.8.1`, in-core `barmanObjectStore` (chart default; not the barman-cloud plugin).

## Global Constraints

- Kubernetes/k3d/Docker only on this private worker.
- Unique cluster names: `k3d-dr-source`, `k3d-dr-recovery` (never `homelab-sandbox`).
- Unique kubeconfigs, API ports, env suffix, MinIO prefix `k3d-dr-pr80-<runid>/`.
- Never `just destroy`, `just k3d-down`, `k3d cluster delete`, Tailscale device delete.
- Never print decrypted secrets, plan/state dumps, or credentials.
- `just provision` at most once, after MinIO + backup env are ready.
- Main module (`terraform/postgresql.tf`) unchanged unless restore wiring cannot be expressed in the example.

## Files

- Create: `examples/disaster-recovery/justfile`
- Create: `examples/disaster-recovery/README.md`
- Create: `examples/disaster-recovery/k3d-local/*.tf` (local backend, isolation variables)
- Create: `examples/disaster-recovery/k3d-local/tests/isolation.tftest.hcl`
- Create: `examples/disaster-recovery/tests/isolation.sh`
- Create: restore values for CNPG `mode=recovery` / `method=object_store`

## Runtime sequence (evidence)

1. Isolation tests (TDD) → just list/dry-run → terraform fmt/validate/test.
2. Host MinIO + unique prefix.
3. `K3D_CLUSTER_NAME=k3d-dr-source` `just k3d-up` then `just provision` **once**.
4. Native barman on source Cluster; synthetic marker; Backup CR; wait Completed + objects.
5. Fresh recovery cluster; helm recovery; compare marker count/hash; optional target-only write.

## Out of scope

- Full Argo/app restore, source-failure drills, paid infra, state migration, cleanup.
