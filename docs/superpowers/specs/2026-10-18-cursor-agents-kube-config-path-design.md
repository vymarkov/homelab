# Design: Cursor agents `KUBE_CONFIG_PATH` in examples/complete

Date: 2026-10-18  
Status: approved for implementation planning  
Related: [cursor agents extra_env design](2026-10-18-cursor-agents-extra-env-design.md), ADR-010

## Goal

Give Cursor My Machines workers launched via `examples/complete` the env var
`KUBE_CONFIG_PATH=/workspace/kubeconfig` so tools that honor that variable
look at the workspace repo’s kubeconfig path (aligned with local
`just k3d-env` / repo-root `./kubeconfig`).

## Decisions (from brainstorming)

| Topic | Choice |
| --- | --- |
| Scope | Env var only — do not create or mount the kubeconfig file |
| Where | `examples/complete` only — module unchanged |
| Injection | `merge(local.secrets.cursor.extra_env, { KUBE_CONFIG_PATH = "/workspace/kubeconfig" })` in `main.tf` |
| `KUBECONFIG` | Not set (only `KUBE_CONFIG_PATH`) |
| Path in SOPS | No — path is not a secret; keep plaintext in Git |

## Architecture

```
secrets.cursor.extra_env (SOPS) ──┐
                                  ├─ merge ──► config.extra_env ──► Secret cursor-extra-env + envFrom
KUBE_CONFIG_PATH=/workspace/... ──┘
```

Worker `WORKER_DIR` remains `/workspace` (cloned k8s-homelab). The path
`/workspace/kubeconfig` matches the gitignored repo-root kubeconfig
filename; this design does **not** guarantee the file exists on the PVC.

## Changes

1. **[`examples/complete/main.tf`](../../../examples/complete/main.tf)** — merge the literal into `cursor_self_hosted_agents_config.extra_env` as above. Literal last so it overrides a colliding SOPS key.
2. **[`examples/complete/README.md`](../../../examples/complete/README.md)** — one sentence under secrets/`extra_env`: agents get `KUBE_CONFIG_PATH=/workspace/kubeconfig`; file provisioning is out of scope.

## Out of scope

- Module-level default `KUBE_CONFIG_PATH`
- Setting `KUBECONFIG`
- Mounting, generating, or copying kubeconfig into the worker
- Root / `examples/disaster-recovery` call-site changes

## Acceptance

1. `terraform -chdir=examples/complete validate` succeeds.
2. Planned worker config includes `KUBE_CONFIG_PATH=/workspace/kubeconfig` in the extra-env Secret (alongside existing SOPS extras such as `SOPS_AGE_KEY`).
3. Module under `terraform/modules/cursor-self-hosted-agents/` is unchanged.
