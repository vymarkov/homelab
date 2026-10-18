# ADR-014: Cursor self-hosted agents run a fixed replica count (remove the HPA)

## Status

Proposed

## Date

2026-10-18

## Context

[ADR-010](ADR-010-cursor-my-machines-dind.md) runs Cursor My Machines workers
as a StatefulSet from the nested module
[`terraform/modules/cursor-self-hosted-agents`](../../terraform/modules/cursor-self-hosted-agents/).
ADR-010 Decision 4 gives the module two knobs, `replicas_min` and
`replicas_max`. When `max > min`, the module adds
`kubernetes_horizontal_pod_autoscaler_v1.cursor_agent`: `autoscaling/v1`,
CPU target 80% of the 500m request, targeting `cursor-agent-<env>`. In that
case the StatefulSet `replicas` is left `null`, so the HPA owns the count.
ADR-010 already called this "a blunt instrument" and deferred real
(queue-based) autoscaling.

In practice the HPA never runs. The module default and every plaintext
caller (`terraform/variables.tf`, `terraform-dr/variables.tf`,
`examples/complete/main.tf`) use `1`/`1`, so its `count` is `0`. If it did
run, it would do harm:

- A worker's CPU reflects the agent runs already assigned to that pod. A new
  pod does not take load off them, so CPU is not a "machine needed" signal.
- StatefulSet scale-in removes the highest ordinal, whether or not it holds a
  live agent session (60 s grace period).
- Each scale-out starts cold. It gets a new 50 GiB `local-path` PVC, runs the
  ownership init container, clones k8s-homelab and dotfiles, runs
  `devbox install`, and starts DinD. That takes minutes, and the CPU spike
  that triggered it is over by then.
- Scale-in keeps the PVCs, so churn leaves orphan volumes on node disk.
- Every replica is a separately named machine (`homelab-cursor-agent-<env>-<n>`).
  Machines appearing and disappearing on their own are hard to follow.
- The HPA needs metrics-server, which `terraform-talos/` does not install
  ([AGENTS.md](../../AGENTS.md) "Known cases").

The repo is about to go public (pre-public checklist in `TODO.md`).
The module has no consumers outside this repo, and all of them use a local
`source`.

## Decision

1. **No autoscaling in the module.** Delete
   `kubernetes_horizontal_pod_autoscaler_v1.cursor_agent`, `local.enable_hpa`,
   and the `null` branch of the StatefulSet `replicas`.
2. **One fixed count.** The `config` object replaces `replicas_min` /
   `replicas_max` with `replicas` (`number`, **required** in the object type,
   default object value `1`). The StatefulSet gets
   `replicas = local.deploy ? var.config.replicas : 0`. The preconditions
   check `replicas >= 1` and the pod-name length for ordinal `replicas - 1`.
   `machine_names` lists `replicas` names.
3. **Required, not optional.** If a SOPS tfvars file still sets only the old
   keys, `plan` fails with `attribute "replicas" is required` instead of
   silently falling back to a default. Extra (old) keys next to `replicas`
   are dropped by type conversion and do no harm.
4. **Same-PR caller update.** `terraform/` (root variable and module call),
   `terraform-dr/variables.tf`, `examples/complete/main.tf`, and the
   encrypted tfvars that set the object all change together. No deprecation
   window.
5. **Plain deletion, no `removed` / `moved` blocks.** Where an HPA exists in
   state, the plan destroys it. `removed { lifecycle { destroy = false } }` is
   rejected because it would leave a live HPA fighting Terraform over
   `spec.replicas`. No surviving resource address changes.
6. **Scaling is a reviewed apply.** To change the worker count, change
   `replicas`, review the plan (ADR-010 rule for prod), and apply.
7. **Tests.** A plan-only `terraform test` under the module
   (`tests/replicas.tftest.hcl`, `mock_provider "kubernetes"`) runs through a
   harness root (`tests/harness/`). The module cannot be the test root,
   because its outputs derive from sensitive inputs.
8. **On acceptance, this ADR supersedes ADR-010 Decision 4** (replica bounds
   and HPA). ADR-010 gets a one-line cross-reference. The rest of ADR-010
   stands. Queue-based autoscaling stays deferred and would need its own ADR.

### Rollout

1. Read the live count: `kubectl get hpa,sts -n cursor-agents`.
2. Set `replicas` to that count in the SOPS tfvars (`sops <file>`).
3. k3d first (`examples/complete`), then prod with a reviewed
   `plan -out=` artifact. Apply only with the operator's approval.

### Verify

- `terraform fmt -check -recursive`; `terraform validate` in `terraform/`,
  `terraform-dr/`, `examples/complete/`; module `terraform test` gives
  2 passed.
- `rg 'horizontal_pod_autoscaler|enable_hpa|replicas_min|replicas_max' terraform terraform-dr examples`
  finds nothing.
- Plan: no changes for the module when no HPA existed and `replicas`
  equals the old `min`. Otherwise exactly one HPA destroy plus at most an
  in-place `replicas` update, with `0 to replace` on the StatefulSet.
- After apply: `kubectl get hpa -n cursor-agents` gives `No resources found`.
  StatefulSet `spec.replicas` equals `replicas`. Pods are Running with
  unchanged RESTARTS, and the worker shows in My Machines.

## Alternatives Considered

### Delete only the HPA, keep `replicas_min` / `replicas_max`

- Pros: Smallest diff. Callers that already use equal values do not change.
- Cons: The public module keeps a min/max API for something that has no
  range. It needs a `min == max` precondition, so autoscaling configs fail
  anyway, and the docs must explain two numbers.
- Rejected: the API should say what the module does.

### Deprecation window (`replicas` optional, old keys kept as a fallback)

- Pros: No caller has to change in the first PR.
- Cons: Two PRs and a fallback expression to protect consumers who do not
  exist. Every caller is in this repo, and it delays the pre-public cleanup.
- Rejected: one breaking PR with all callers updated.

### Keep autoscaling, switch to a better metric

- Pros: Could scale on real demand.
- Cons: My Machines exposes no pending-queue metric the cluster can read.
  Building one (Cursor API poller, custom/external metrics adapter) is a
  project of its own, and it still runs into StatefulSet scale-in killing
  live sessions.
- Rejected for now: stays deferred, as in ADR-010.

## Consequences

- Breaking module input change. A tfvars file that still has only
  `replicas_min` / `replicas_max` fails `plan` until it is edited, which is
  intended.
- If an HPA had scaled a cluster above the new `replicas`, the apply
  terminates the highest ordinals and their sessions. Rollout step 1 avoids
  this. PVCs of removed ordinals are retained (manual GC, module README).
- No metrics-server dependency for the workers on any cluster.
- Capacity planning is explicit: node disk is `replicas` × PVC size.
- Coder's planned dev/prod worker-pool split (separate pool and
  `CURSOR_API_KEY` for k3d) also touches the module interface. The
  recommended order is to land this ADR's PR first, then rebase the pool PR
  onto `replicas`.
- Implementation PR: [docs/superpowers/specs/2026-10-18-cursor-agents-remove-hpa-design.md](../superpowers/specs/2026-10-18-cursor-agents-remove-hpa-design.md),
  [docs/superpowers/plans/2026-10-18-cursor-agents-remove-hpa-plan.md](../superpowers/plans/2026-10-18-cursor-agents-remove-hpa-plan.md).
