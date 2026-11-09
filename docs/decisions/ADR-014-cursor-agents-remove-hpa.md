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
caller (`terraform/variables.tf`, `examples/disaster-recovery/variables.tf`,
`examples/complete/main.tf`) use `1`/`1`, so its `count` is `0`. If it did
run, it would do harm:

- A worker's CPU reflects the agent runs already assigned to that pod. A new
  pod does not take load off them, so CPU is not a "machine needed" signal.
- StatefulSet scale-in removes the highest ordinal, whether or not it holds a
  live agent session (60 s grace period).
- Each scale-out is slow. An ordinal that was never used gets a new 50 GiB
  `local-path` PVC, with an empty Docker graph and a full clone. An ordinal
  used before re-attaches its retained PVC (ADR-010 Decision 7). Either way
  the pod runs the ownership init container, fetches k8s-homelab and
  dotfiles, runs `devbox install`, and starts DinD. That takes minutes, and
  the CPU spike that triggered it is over by then.
- Scale-in keeps the PVCs, so churn leaves volumes on node disk.
- The pod has no `preStop` hook that unregisters the worker, so an ordinal
  removed by scale-in stays a stale registered machine
  (`homelab-cursor-agent-<env>-<n>`) until Cursor expires it.
- The HPA needs metrics-server, which `terraform-talos/` does not install
  ([AGENTS.md](../../AGENTS.md) "Known cases").

The repo is about to go public. A pre-public checklist that includes this
change is proposed for `TODO.md` in open PR #44.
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
   require a whole number `>= 0` and check the pod-name length for ordinal
   `max(replicas - 1, 0)`. `machine_names` lists `replicas` names. A new
   module output `replicas` reports the StatefulSet `spec.replicas`.
   `replicas = 0` **pauses** the workers: the namespace, Secrets, StatefulSet
   and PVCs stay, and no pods run. `enabled = false` is not a pause, because
   it destroys the namespace and its PVCs.
3. **Required, not optional.** If a SOPS tfvars file still sets only the old
   keys, `plan` fails with `attribute "replicas" is required` instead of
   silently falling back to a default. Extra (old) keys next to `replicas`
   are dropped by type conversion and do no harm.
4. **Same-PR caller update.** `terraform/` (root variable and module call),
   `examples/disaster-recovery/variables.tf`, `examples/complete/main.tf`, and the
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
   harness root (`tests/harness/`). It checks the fixed count via the
   `replicas` output, the closed gate, and pause. The module cannot be the
   test root, because its outputs derive from sensitive inputs. An `rg`
   leftover scan covers "no HPA remains".
8. **On acceptance, this ADR supersedes ADR-010 Decision 4** (replica bounds
   and HPA). ADR-010 gets a one-line cross-reference. The rest of ADR-010
   stands. Queue-based autoscaling stays deferred and would need its own ADR.
9. **Out of scope: the dev/prod worker name collision.** This ADR does
   **not** change worker names and does **not** resolve the collision where
   k3d (`examples/complete`, `env = "sandbox"`) registers the same
   `homelab-cursor-agent-sandbox-<n>` names as the real workers. That belongs
   to the planned dev worker pool, with its own `CURSOR_API_KEY` and an
   ADR-010 addendum, which does not wait for this ADR.

### Rollout

Every kubectl command names its cluster (`--context <prod>`, or
`--kubeconfig <k3d kubeconfig>`). Never rely on the current context.

Zero-downtime order for the encrypted tfvars:

1. Read the live count:
   `kubectl --context <prod> get hpa,sts -n cursor-agents`.
2. **Before merge**, the owner adds `replicas = <live count>` with `sops` to
   `terraform/terraform.enc.tfvars` and `examples/disaster-recovery/terraform.enc.tfvars`,
   **next to** the old `replicas_min` / `replicas_max` keys. On TF 1.15 the
   current code silently drops the extra attribute, so nothing changes yet.
   Without this step, the merged code makes the **whole** prod and DR plan
   fail (root variable type error), not just the worker resources.
3. Merge.
4. Remove the old keys in a later commit. The new code silently drops them
   in the meantime.
5. k3d (`examples/complete`): **plan only** until the dev worker pool exists.
   Applying it would register workers under the prod names.
6. Prod: record the real root and command, take a before-snapshot (pods,
   uids, restart counts), get a reviewed `plan -out=` artifact, and apply
   only with the operator's approval.

### Verify

- `terraform fmt -check -recursive`; `terraform validate` in `terraform/`,
  `examples/disaster-recovery/`, `examples/complete/`; module `terraform test` gives
  3 passed.
- `rg 'horizontal_pod_autoscaler|enable_hpa|replicas_min|replicas_max' terraform examples/disaster-recovery examples`
  finds nothing.
- Plan: no changes for the module when no HPA existed and `replicas`
  equals the old `min`. Otherwise exactly one HPA destroy plus at most an
  in-place `replicas` update, with `0 to replace` on the StatefulSet.
- After apply, against `--context <prod>`:
  - `get hpa` gives `No resources found`.
  - StatefulSet `spec.replicas` equals `replicas`.
  - Pod uids and restart counts are unchanged against the before-snapshot.
  - The pod log has `Starting Cursor agent worker: homelab-cursor-agent-<env>-<n>`,
    matching the `machine_names` output.
- "Shows in My Machines" is not evidence on its own. It only counts once no
  k3d worker with the same name is running.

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
  `replicas_min` / `replicas_max` fails `plan` for the **whole** root (prod
  or DR), not just the workers, until it is edited. That is why the
  Rollout adds `replicas` next to the old keys before merge.
- If an HPA had scaled a cluster above the new `replicas`, the apply
  terminates the highest ordinals and their sessions. Rollout step 1 avoids
  this. PVCs of removed ordinals are retained (manual GC, module README).
- No metrics-server dependency for the workers on any cluster.
- Capacity planning is explicit: node disk is `replicas` × PVC size (plus
  retained PVCs of removed ordinals).
- `replicas = 0` is a way to pause workers without losing their PVCs.
  It does not stop the image warmer introduced in PR #36, which keeps
  running independently of the worker count.
- **The dev/prod worker name collision remains** after this ADR. Until the
  dev worker pool lands, k3d must not run workers with `env = "sandbox"`
  alongside the real ones, and verification must use explicit kube contexts.
- The planned dev worker-pool PR also touches the module interface. The
  recommended order is to land PR #46 (this ADR plus the implementation) first, then
  rebase the pool PR onto `replicas`. The pool PR does not wait if it is
  ready first.
- Removing scale-in does not remove stale machines on manual scale-down. A
  `preStop` unregister hook is a separate follow-up.
- Design and plan: [docs/superpowers/specs/2026-10-18-cursor-agents-remove-hpa-design.md](../superpowers/specs/2026-10-18-cursor-agents-remove-hpa-design.md),
  [docs/superpowers/plans/2026-10-18-cursor-agents-remove-hpa-plan.md](../superpowers/plans/2026-10-18-cursor-agents-remove-hpa-plan.md).
- Implementation PR: https://github.com/vymarkov/k8s-homelab/pull/46 (lands
  together with this ADR, the design and the plan).
