# Design: remove the HPA from `terraform/modules/cursor-self-hosted-agents`

- **Date:** 2026-10-18
- **Status:** design approved with the owner's decisions of 2026-10-18 (§10), revised after the PR #46 review; implemented in PR #46 (`bb760da` module, `df6fb54` ADR-010 cross-reference); rollout pending
- **Repo / base:** `vymarkov/k8s-homelab`, `master` @ `7646ff0`
- **Related:** ADR-010 (Cursor My Machines worker), ADR-014 (decision record for this work), PR #43, PR #45, PR #44 (open; adds the pre-public checklist to `TODO.md`)
- **Process:** superpowers `brainstorming` → this spec → `writing-plans` (companion plan:
  `docs/superpowers/plans/2026-10-18-cursor-agents-remove-hpa-plan.md`)
- **Location:** this file, `docs/superpowers/plans/2026-10-18-cursor-agents-remove-hpa-plan.md`,
  `docs/decisions/ADR-014-cursor-agents-remove-hpa.md` and the implementation (module, callers,
  tests, ADR-010 one-line cross-reference) **land together in PR #46**. Flipping ADR-014 to
  Accepted is a later close-out commit after real-cluster verification (§5.4). This follows the pattern of
  the existing `2026-10-18-examples-complete-sops-*` docs.

## 1. Goal

Item 3 of the "Before making the repository public" checklist (proposed for `TODO.md` in open PR #44;
not on master yet):

> Refactor `terraform/modules/cursor-self-hosted-agents` to remove the HPA, which serves no purpose

After the change, the module runs a fixed-size StatefulSet. The replica count is one explicit
number, and there is no autoscaling code or autoscaling wording left in the module, its callers,
or its docs.

## 2. Current state (master @ 7646ff0)

### 2.1 Module files

| File | HPA-related content |
| --- | --- |
| `main.tf` | `locals.replica_count`, `locals.enable_hpa`, STS `spec.replicas`, two STS `precondition`s on `replicas_max`, resource `kubernetes_horizontal_pod_autoscaler_v1.cursor_agent` |
| `variables.tf` | `config.replicas_min` / `config.replicas_max` (both required `number`, default `1`/`1`) |
| `outputs.tf` | `machine_names` iterates `range(var.config.replicas_min)` |
| `README.md` | `config` table rows `replicas_min` "Minimum replicas", `replicas_max` "Maximum replicas"; "PVC Garbage Collection" talks about scale-down (still valid without HPA) |
| `versions.tf` | `required_version = ">= 1.15.0"`, `hashicorp/kubernetes ~> 2.35` (lock files pin **2.38.0**) |
| `start.sh` | nothing HPA-related |

### 2.2 The HPA

```hcl
# main.tf (end of file)
resource "kubernetes_horizontal_pod_autoscaler_v1" "cursor_agent" {
  count = local.enable_hpa ? 1 : 0          # enable_hpa = local.deploy && replicas_max > replicas_min
  metadata {
    name      = local.sts_name               # "cursor-agent-${var.env}"
    namespace = kubernetes_namespace_v1.cursor_agents[0].metadata[0].name
  }
  spec {
    min_replicas = var.config.replicas_min
    max_replicas = var.config.replicas_max
    target_cpu_utilization_percentage = 80
    scale_target_ref {
      api_version = "apps/v1"
      kind        = "StatefulSet"
      name        = kubernetes_stateful_set_v1.cursor_agent[0].metadata[0].name   # cursor-agent-<env>
    }
  }
}
```

- **API:** `autoscaling/v1` (`_v1` resource), CPU only, target 80% of the **request** (`500m`, so it
  scales out at about 400m average CPU per pod).
- **Exists only when `replicas_max > replicas_min`.** With the defaults (`1`/`1`) and with every
  plaintext config in the repo, `count = 0`.
- **State addresses (when it exists):**
  - root `terraform/`: `module.cursor_self_hosted_agents.kubernetes_horizontal_pod_autoscaler_v1.cursor_agent[0]`
  - `examples/complete` and `examples/disaster-recovery`: `module.k8s.module.cursor_self_hosted_agents.kubernetes_horizontal_pod_autoscaler_v1.cursor_agent[0]`

### 2.3 How the StatefulSet replica count interacts with it

```hcl
locals {
  replica_count = local.deploy ? (var.config.replicas_max > var.config.replicas_min ? var.config.replicas_min : var.config.replicas_min) : 0
  enable_hpa    = local.deploy && var.config.replicas_max > var.config.replicas_min
}
resource "kubernetes_stateful_set_v1" "cursor_agent" {
  lifecycle {
    precondition { condition = var.config.replicas_max >= 1 ... }
    precondition { condition = length("cursor-agent-${var.env}-${var.config.replicas_max - 1}") <= 63 ... }
  }
  spec {
    replicas = local.enable_hpa ? null : local.replica_count
  }
}
```

- There is **no** `lifecycle { ignore_changes = [spec[0].replicas] }`. Instead, `replicas` is set to
  `null` when the HPA exists. In provider 2.38.0, `spec.replicas` is `string`, **optional + computed**
  (checked with `terraform providers schema -json`). With `null`, Terraform keeps whatever count the
  HPA set and does not fight it.
- The `replica_count` ternary has the same value in both branches (dead logic).
- `machine_names` uses `replicas_min`, so under an HPA it would under-report the live machines.
- The name-length precondition uses `replicas_max`. That is the right bound today; after the change
  it must use the fixed count.

### 2.4 Consumers (module calls and pass-through)

| Root | How it consumes | HPA-related inputs | Backend |
| --- | --- | --- | --- |
| `terraform/cursor-self-hosted-agents.tf` | `module "cursor_self_hosted_agents" { source = "./modules/cursor-self-hosted-agents" }`; maps each field of `var.cursor_self_hosted_agents_config` explicitly | `replicas_min`, `replicas_max` (lines 12–13) | Neon `pg` |
| `terraform/variables.tf` | root `variable "cursor_self_hosted_agents_config"` object (same shape) | type lines 338–339, default lines 352–353 | — |
| `terraform/terraform.enc.tfvars` | SOPS-encrypted (whole file is one `data` blob, so nothing is readable without the age key) | **unknown**, may set `replicas_min/max` | — |
| `examples/disaster-recovery/main.tf` + `variables.tf` | `module "k8s" { source = "../../terraform" }`; passes the whole object; own copy of the object variable | type lines 328–329, default lines 342–343 | Neon `pg`; workers disabled in DR per ADR-010 |
| `examples/disaster-recovery/terraform.enc.tfvars` | SOPS-encrypted | unknown | — |
| `examples/complete/main.tf` (was `terraform-dev/`, moved today in `6d72634`) | `module "k8s" { source = "../../terraform" }` with a literal object | `replicas_min = 1`, `replicas_max = 1` (lines 75–76) | local state |
| `coder/templates/kubernetes` | does not use the module | — | — |

Code search across all `vymarkov/*` repos for `cursor_self_hosted_agents_config` finds only these
files. There is no separate `terraform-dev` repo on GitHub.

**Module outputs** (`deploy`, `enabled_incomplete`, `namespace`, `machine_names`) are re-exported
only by `terraform/cursor-self-hosted-agents.tf`. No caller reads anything HPA-specific.

### 2.5 Docs that mention the HPA or min/max

- Module `README.md`: `replicas_min` / `replicas_max` rows.
- `docs/decisions/ADR-010-cursor-my-machines-dind.md`: Decision 4 "Replica bounds", Decision 10
  (out of scope: "claim-queue HPA"), Acceptance rows 2/3/4, Alternatives "Claim-queue /
  Cursor-API-driven autoscaling: Deferred — CPU HPA only when `max > min`", Risks "Disk cost
  scales with max", "CPU HPA is a blunt instrument", "HPA churn", Implementation steps 3, 4 and 8
  (gate matrix `max>min → STS + HPA`), Operator step 2 (`replicas_min` / `replicas_max` in tfvars)
  and step 4 ("1 × max PVCs").
- `AGENTS.md` "Known cases" table: a **generic** HPA→metrics-server row. It is not specific to this
  module, so it stays.

### 2.6 Recent history

- PR #43 (merged 2026-10-11): worker runs as `node`, plus the `fix-workspace-ownership` init container.
- PR #45 (merged 2026-10-11 without CI or review): `~/.cursor` on a PVC subPath. At the time of
  writing it was applied to k3d only, not yet through `terraform/`.
- PR #44 (open): adds the pre-public checklist containing this task.
- **Planned, not yet in the repo:** a dev worker-pool PR that gives k3d a separate pool with its
  own `CURSOR_API_KEY` (and an ADR-010 addendum). It exists because of the **dev/prod worker name
  collision**: k3d (`examples/complete`, `env = "sandbox"`) registers the same
  `homelab-cursor-agent-sandbox-<n>` names as the real workers. That collision is independent of
  the HPA, and this work does **not** fix it (§7, §9). The pool PR also touches the module
  interface, so the two PRs must be sequenced (§7).

## 3. Why the HPA serves no purpose (from the code)

1. **It is never created in any known config.** Defaults and every plaintext caller use `1`/`1`, so
   `count = 0`. The code is dead in practice and only costs reading time.
2. **The metric is wrong.** A My Machines worker is a long-lived process
   (`cursor-agent worker` probed with `pgrep`). Its CPU reflects the agent runs **already
   assigned** to that pod. Adding a pod does not take load off an existing run. ADR-010 itself
   says "CPU HPA is a blunt instrument — not 'agent waiting for a machine'" and defers a
   queue-based metric.
3. **Scale-down is destructive.** The StatefulSet removes the **highest ordinal** without knowing
   whether it holds a live agent session. With `termination_grace_period_seconds = 60`, an HPA
   scale-in can kill a run mid-task.
4. **Scale-up is slow.** An ordinal that was never used gets a fresh 50 GiB `local-path` PVC,
   so it starts with an empty Docker graph and a full clone. An ordinal used before re-attaches its
   retained PVC (ADR-010 Decision 7), but it still runs the init `chown`, fetches the workspace and
   dotfiles, runs `devbox install`, and starts DinD. The startup probe allows up to about 155 s,
   and real cold starts take minutes. By the time the pod registers, the CPU spike that triggered
   it is over.
5. **PVCs are retained on scale-down** (README "PVC Garbage Collection"), so HPA churn leaves
   volumes on node disk.
6. **Scale-in leaves stale machines.** The pod has no `preStop` hook that unregisters the worker
   (`agent worker stop`), so an ordinal removed by scale-in stays registered as a stale machine
   until Cursor expires it. Each replica is a separately named machine
   (`homelab-cursor-agent-<env>-<n>`), so machines that appear and go stale on their own are hard
   to follow.
7. **It depends on metrics-server,** which `AGENTS.md` notes is not installed on
    the target cluster. Without it the HPA sits in `FailedGetResourceMetric`, which is noise.
8. **The `null`-replicas branch adds coupling** (`enable_hpa`, a ternary in `spec.replicas`, a
   dead `replica_count` ternary, `machine_names` drifting from reality).

## 4. Brainstorming record

The owner was not available during brainstorming, so each clarifying question was first answered from
the repo. His decisions of 2026-10-18 are recorded in §10.

| Question | Resolution |
| --- | --- |
| Keep any form of autoscaling? | No. Owner: "serves no purpose". ADR-010 already defers real (queue-based) autoscaling. |
| Who consumes the module? | Only in-repo roots (§2.4), all via local `source`. No external or registry consumers. |
| Is the repo public yet? | No, it is private. Breaking the module API now costs nothing outside this repo. |
| Terraform / OpenTofu? | Terraform only: `devbox.json` `terraform@1.15.0`, module `required_version >= 1.15.0`, CI `hashicorp/setup-terraform@v3`. No OpenTofu anywhere. |
| Is there module CI? | No. The only Terraform workflow is `dr-test.yaml` (manual `workflow_dispatch`, failing since 2026-10-09). There is no tflint config and no `terraform test` for this module. |
| Does live state contain an HPA? | Plaintext configs: no. Prod and DR tfvars are encrypted, so unknown. Not pursued up front (§10); the rollout reads the live count (plan Task 3, Step 1). |
| Field name? | `replicas` (owner approved). |
| How to record the decision? | A **new ADR-014**, not an ADR-010 amendment (owner). |

### 4.1 Approaches

**A. Replace `replicas_min` / `replicas_max` with one required `replicas` field, delete the HPA,
update every in-repo caller in the same PR (recommended).**
- Pros: the API says what the module does (a fixed count). It removes `enable_hpa`, the dead
  ternary and the `null` branch, and fixes `machine_names`. Clean for going public.
  Making `replicas` **required** means a stale SOPS tfvars that still has only the old keys fails
  `plan` loudly ("attribute "replicas" is required", reproduced on TF 1.15.0) instead of silently
  falling back to a default. Extra keys are dropped silently, so tfvars containing both old and new
  keys keep working.
- Cons: breaking change to the module input and both root variables. The encrypted
  `terraform/terraform.enc.tfvars` (and the DR one, if it sets the object) must get `replicas` with
  SOPS **before merge** (zero-downtime order, §7).

**B. Delete only the HPA resource; keep `replicas_min` / `replicas_max`; always use
`replicas_min`; add a precondition `replicas_min == replicas_max`.**
- Pros: smallest diff. No caller or tfvars edits if they already use equal values.
- Cons: leaves a misleading "min/max" API in a module about to go public. The precondition turns a
  former autoscaling config into a hard failure anyway, so callers may still need edits. Docs still
  have to explain why there are two numbers.

**C. Deprecation window: add `replicas = optional(number)`, keep `replicas_min` / `replicas_max`
as optional and deprecated (used only as a fallback), delete them in a later PR.**
- Pros: no caller has to change in the first PR.
- Cons: two PRs and a fallback expression for a module that has no external consumers and a local
  `source`. The point of a deprecation window is to protect people you cannot coordinate with, and
  here everyone is in this repo. It also delays the "clean before public" goal.

**Recommendation: A.** All consumers live in this repo, the repo is still private, and the task is
an explicit pre-public cleanup.

## 5. Design (approach A)

### 5.1 Module interface

`variable "config"` object:

```hcl
-    replicas_min       = number
-    replicas_max       = number
+    replicas           = number
```

default object: `replicas_min = 1` / `replicas_max = 1` → `replicas = 1`.
Description: `"... (knobs: mode, fixed replica count, image, namespace, PVC)"`.

Validation (StatefulSet preconditions, active only when the deploy gate passes):
`replicas >= 0 && floor(replicas) == replicas`. `replicas = 0` is allowed as **pause**: the
namespace, Secrets, StatefulSet and PVCs stay, and no pods run. `enabled = false` is not a pause,
because it destroys the namespace and with it the PVCs (worker checkouts and Docker graphs).
Pausing with `replicas = 0` does not stop the image warmer introduced in PR #36, which keeps running
independently of the worker count.

Outputs: existing names unchanged. `machine_names` uses `range(var.config.replicas)`. **New
`replicas` output**: `local.deploy ? tonumber(kubernetes_stateful_set_v1.cursor_agent[0].spec[0].replicas) : 0`.
It is read from the StatefulSet spec itself, so tests (and operators) can see the count actually
set. Only the module exposes it. `terraform/` does not re-export it, because of §6.3.

### 5.2 Module internals (`main.tf`)

- `locals`: drop `enable_hpa`; `replica_count = local.deploy ? var.config.replicas : 0`.
- STS: `replicas = local.replica_count`. Preconditions use `var.config.replicas`: whole number
  `>= 0`, and the pod name length for ordinal `max(replicas - 1, 0)`.
- Delete `resource "kubernetes_horizontal_pod_autoscaler_v1" "cursor_agent"` and its comment.
- **No `removed` block, no `moved` block.** See §6.2.

### 5.3 Callers

- `terraform/variables.tf`: same object change in type and default.
- `terraform/cursor-self-hosted-agents.tf`: map `replicas = var.cursor_self_hosted_agents_config.replicas`.
- `examples/disaster-recovery/variables.tf`: same object change, because the DR object is passed straight into
  `terraform/`'s variable and the shapes must match.
- `examples/complete/main.tf`: `replicas = 1`.
- `terraform/terraform.enc.tfvars` (and `examples/disaster-recovery/terraform.enc.tfvars` if it sets the object):
  SOPS edit by the owner (age-key holder), in the zero-downtime order of §7. **Before merge**, add
  `replicas = <current live count>` next to the old keys. Remove the old keys later.

### 5.4 Docs

- Module `README.md`:
  - The `config` table gets one `replicas` row.
  - The outputs table gets the `replicas` row.
  - A "Scaling" section covers: change `replicas` and apply; scale-down removes the highest
    ordinals first and keeps their PVCs; no `preStop` unregister; `replicas = 0` pauses, whereas
    `enabled = false` destroys the namespace and its PVCs.
- **ADR-014**, `docs/decisions/ADR-014-cursor-agents-remove-hpa.md`, status `Proposed`, ships in
  PR #46 together with the implementation. It uses the repo's ADR format (Status / Date / Context / Decision /
  Alternatives Considered / Consequences, like ADR-012). On acceptance it supersedes ADR-010
  Decision 4. It states explicitly that it does **not** resolve the dev/prod worker name
  collision. Its "Implementation PR:" line links
  https://github.com/vymarkov/k8s-homelab/pull/46. It stays `Proposed` until verified on the real
  cluster. A close-out commit then flips it to Accepted (plan Task 4, Step 6).
  - Number check (GitHub, 2026-10-18): `master` has ADR-001…ADR-012. Open PR #42 adds ADR-013
    (Homepage). No open branch has ADR-014, so **014** is the next free number. Caveat: open PR
    #36 adds a *second* `ADR-012-node-image-refresh.md`, which collides with master's ADR-012. If
    #36 is renumbered before this PR merges, re-check that 014 is still free. Whichever of #36, #42
    and #46 merges last owns any renumbering (plan Task 2, Step 1 re-checks).
- ADR-010: **only a one-line cross-reference**, added in PR #46 (`df6fb54`) to its Status
  section: "Decision 4 (replica bounds / HPA) is superseded by ADR-014 once accepted". No other
  ADR-010 edits; its HPA wording stays as history.
- `AGENTS.md`: no change (the generic HPA row stays valid).
- `TODO.md`: the checklist exists only in open PR #44. Tick the item in the close-out commit if
  #44 has merged by then.

### 5.5 Tests (new, follows ADR-010 step 8 "prefer `terraform test` under the module")

- `terraform/modules/cursor-self-hosted-agents/tests/replicas.tftest.hcl` with
  `mock_provider "kubernetes" {}` and `command = plan`. No cluster or credentials needed.
- The module **cannot be the test root itself**. `local.deploy` depends on sensitive inputs, so
  every output is sensitive and Terraform rejects them as unmarked root outputs ("Output refers to
  sensitive values", reproduced on TF 1.15.0). Tests therefore run through a tiny harness root
  `tests/harness/main.tf` that calls `../..` and re-exports `nonsensitive()` outputs.
- Runs:
  1. Gate on, `replicas = 2`: `deploy == true`,
     `machine_names == ["homelab-cursor-agent-sandbox-0","homelab-cursor-agent-sandbox-1"]` and
     `replicas == 2`. The last one checks StatefulSet `spec.replicas` through the new output.
  2. `enabled = false`: `deploy == false`, `machine_names == []`, `replicas == 0`.
  3. `replicas = 0` with the gate on: `deploy == true`, `replicas == 0`, `machine_names == []`
     (pause).
- Prototyped with TF 1.15.0 + kubernetes 2.38.0:
  - The tests **fail** on current master ("attributes "replicas_max" and "replicas_min" are
    required"; 0 passed, 1 failed, 2 skipped).
  - They **pass** with the change (3 passed).
  - `replicas = 1.5` is rejected by the precondition.
- "HPA is gone" cannot be asserted with mocks, because test assertions cannot reference a resource
  that no longer exists in config. It is covered by the `rg` leftover check (plan Task 1 Step 10)
  and by the k3d plan output.

## 6. State impact

### 6.1 What `terraform plan` shows

| Live situation | Plan on the module after the change |
| --- | --- |
| `replicas_min == replicas_max` (every plaintext config, most likely prod too) | HPA was `count = 0`, so nothing in state. STS `replicas` was already `min`. **No changes** for the module, provided the new `replicas` equals the old `min`. |
| `replicas_max > replicas_min` (HPA exists) | `kubernetes_horizontal_pod_autoscaler_v1.cursor_agent[0]` **will be destroyed**. `kubernetes_stateful_set_v1.cursor_agent[0]` **updated in-place**: `spec[0].replicas` goes from the live value the HPA last set (computed attribute, read back on refresh) to `"<replicas>"`, and only if they differ. **No replacement**: `replicas` is not ForceNew and the StatefulSet name, selector and volumeClaimTemplate are unchanged, so PVCs and identities stay. |
| `enabled = false` / gate not passing | No module resources either way. No changes. |

The **risk** is in the second row. If the new `replicas` is lower than the live pod count, the
StatefulSet terminates the highest ordinals (60 s grace) and any agent sessions on them. Their PVCs
are retained. To avoid it, set `replicas` to the live count from
`kubectl --context <prod> get sts` (plan Task 3, Step 1), or drain those machines first.

Ordering: the HPA depends on the StatefulSet, and Terraform normally destroys the dependent HPA
before updating the StatefulSet. Even in a brief overlap, the HPA can only move replicas within
the old `[min, max]`, and the next Terraform apply settles it at `replicas`.

### 6.2 `removed` block vs. plain deletion

- Terraform 1.15 supports `removed` (≥ 1.7). But `removed { lifecycle { destroy = false } }` would
  leave a **live** HPA in the cluster. It would keep scaling the StatefulSet against the now-fixed
  `spec.replicas`, so Terraform and the HPA would fight on every apply. That is wrong here.
- `removed { lifecycle { destroy = true } }` behaves exactly like deleting the resource block. It
  only adds a block that must be cleaned up later, and does nothing where the HPA was never in
  state (the common case).
- **Decision: plain deletion.** No `moved` blocks are needed, because no surviving resource
  address changes.

### 6.3 Pre-existing issue that affects verification (not caused by this change)

A minimal reproduction of `terraform/` as a **root** (the exact `cursor-self-hosted-agents.tf` plus
its root variables, TF 1.15.0, kubernetes 2.38.0) passes `validate`. But `plan` fails with
**"Output refers to sensitive values"** on all four `cursor_agents_*` outputs. The cause is that
`local.deploy` is derived from the sensitive API key, PAT and username. Through `examples/complete`
and `examples/disaster-recovery` the outputs belong to a child module, so it does not trigger.

This is a reproduction, not an observation of prod. PR #43 *was* applied to prod, so prod is
probably planned through another root (a wrapper with a `module.k8s.` prefix) or under conditions
the reproduction does not capture. The plan therefore does not guess. Task 4, Step 2 requires the
real prod root, backend, Terraform version and command to be recorded in the PR before the prod
plan, and Task 4, Step 4 stops and reports if this error appears. Fixing it is out of scope. A
follow-up would wrap the gate booleans and names in `nonsensitive()` inside the module outputs, or
mark the root outputs `sensitive = true`.

## 7. Compatibility and sequencing

- Breaking for any caller passing `replicas_min` / `replicas_max` **without** `replicas`: `plan`
  fails with "attribute "replicas" is required". That is intended, because it forces the SOPS
  tfvars edit. Callers passing both are fine (extra attributes are dropped).
- All in-repo callers are updated in the same PR (#46, `bb760da`).
- **Zero-downtime rollout order for the encrypted tfvars:**
  1. **Before merge**, the owner adds `replicas = <live count>` with `sops` to
     `terraform/terraform.enc.tfvars` and `examples/disaster-recovery/terraform.enc.tfvars`, **next to** the old
     `replicas_min` / `replicas_max` keys. On TF 1.15 the current code silently ignores the extra
     attribute, with no warning (reproduced with a root variable plus `-var-file`).
  2. Merge #46.
  3. Remove the old keys in a later commit. The new code silently ignores them until then.

  If step 1 is skipped, the merged code makes the **whole** prod and DR plan fail
  (`attribute "replicas" is required` on the root variable), not just the worker resources.
- **Sequencing with the planned dev worker-pool PR (recommended order; the owner has not
  confirmed it yet):** both edit `variables.tf` and the root object. **Land PR #46 first**
  (smaller and mechanical), then rebase the pool PR onto `replicas`. The pool PR does
  **not** have to wait. If it is ready first, it lands first and #46 rebases, keeping `replicas`
  per pool.
- **Not a fix for the worker name collision.** Removing the HPA does not change worker names.
  k3d with `env = "sandbox"` still registers `homelab-cursor-agent-sandbox-<n>`, the same names
  as the real sandbox workers. Until the pool PR lands:
  - In k3d this work is **plan-only**. No apply with `enabled = true`, which `examples/complete`
    hardcodes.
  - In prod, verification goes through `kubectl --context <prod>`, pod logs and the module
    outputs, never only through "it shows in My Machines" (§8).

## 8. Verification

1. Static, per root: `terraform fmt -check -recursive` (repo root), `terraform validate` in
   `terraform/`, `examples/disaster-recovery/`, `examples/complete/` (`init -backend=false` is enough for
   validate).
2. Module tests: `terraform -chdir=terraform/modules/cursor-self-hosted-agents test` gives 3 passed.
3. No leftovers: `rg -n 'horizontal_pod_autoscaler|enable_hpa|replicas_min|replicas_max' terraform examples/disaster-recovery examples`
   returns nothing. In `docs/decisions/` the words appear only in ADR-010 (unchanged history plus
   the one-line cross-reference) and ADR-014.
4. k3d (`examples/complete`, local state), **plan only** (§7): no changes for
   `module.k8s.module.cursor_self_hosted_agents.*` when replicas stay at 1. If an HPA exists in that
   state, expect exactly one HPA destroy plus at most an in-place `replicas` update on the
   StatefulSet, with **0 to replace**.
5. Prod, every kubectl call pinned with `--context <prod>`:
   - Take a before-snapshot of the StatefulSet, the pods, and each pod's uid and restart count.
   - Get a reviewed `plan -out=` artifact (ADR-010 rule) from the recorded prod root.
   - **Apply only with the owner's approval.**
   - After apply, `get hpa` returns `No resources found`. StatefulSet `spec.replicas` equals
     `replicas`. Pod uids and restart counts are unchanged against the snapshot.
   - The pod log has `Starting Cursor agent worker: homelab-cursor-agent-<env>-<n>`, matching the
     `machine_names` output.
   - "Visible in My Machines" counts only as extra evidence, and only once no k3d worker with the
     same name is running.

## 9. Out of scope

- Queue-based autoscaling (stays deferred: ADR-010, ADR-014).
- `persistentVolumeClaimRetentionPolicy`.
- Fixing the sensitive-outputs issue (§6.3).
- The dev/prod pool split and the worker name collision it fixes (§7).
- Adding a `preStop` unregister hook (noted in §3 and the README; worth a separate change).
- Re-verifying PR #45 on the real cluster.

## 10. Decisions (owner, 2026-10-18) and remaining open item

| # | Topic | Decision |
| --- | --- | --- |
| 1–3 | Prod/DR replica values, how prod is planned, and the related pre-checks | Not pursued up front. The plan reads live state at rollout (Task 3, Step 1), records the real prod root (Task 4, Step 2) and stops on the §6.3 error (Task 4, Step 4). |
| 4 | Field name | `replicas`, approved. |
| 5 | ADR edit style | A **new ADR-014** (`Proposed`). ADR-010 gets only a one-line cross-reference. |
| 6 | Order vs. the dev worker-pool PR | **Pending.** Recommended: PR #46 lands first. The pool PR does not wait for it (§7). |
| 7 | Commit spec and plan | Yes: `docs/superpowers/specs/2026-10-18-cursor-agents-remove-hpa-design.md` and `docs/superpowers/plans/2026-10-18-cursor-agents-remove-hpa-plan.md`, together with ADR-014 **and the implementation**, in PR #46. |

Open for the owner: only item 6 (merge order). It does not block writing the code. It only decides
which PR rebases.

## 11. Spec self-review (re-run after the PR #46 review)

- Placeholders: none. Line numbers are against `7646ff0` and may shift by ±2. Runtime values (live
  replica count, prod context) are read in the plan, not left as TBDs.
- Consistency:
  - The single-PR flow is described the same way in the header, §5.4 and §10.7: design, plan,
    ADR-014 and the implementation in #46; only the Accepted flip comes later.
  - The tfvars rollout order is described the same way in §4.1 A, §5.3, §7, ADR-014 Rollout and
    plan Task 3: add `replicas` before merge, merge, remove the old keys later.
  - The name collision is out of scope the same way in §2.6, §7, §8.4/§8.5 and §9.
  - `replicas` is defined the same way in §5.1, §5.2 and §5.5: whole number `>= 0`, `0` = pause,
    plus the new output.
  - Plain deletion (§5.2) matches §6.2 and ADR-014 Decision 5.
- Scope: one module, its 3 caller roots, README, tests, the ADR-010 line and the ADR-014 close-out.
  One plan is enough.
- Ambiguity:
  - "Remove HPA" means removing the resource **and** the min/max interface.
  - `replicas` is required on purpose.
  - "Pause" means `replicas = 0`, not `enabled = false`.
  - The merge order is marked "recommended, pending".
- Public-repo hygiene: no chat quotes, internal tool names or local machine paths.
