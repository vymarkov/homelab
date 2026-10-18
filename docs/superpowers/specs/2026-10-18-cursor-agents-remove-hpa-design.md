# Design: remove the HPA from `terraform/modules/cursor-self-hosted-agents`

- **Date:** 2026-10-18
- **Status:** design approved with Vitaly's decisions of 2026-10-18 (§10); ready for implementation
- **Repo / base:** `vymarkov/k8s-homelab`, `master` @ `7646ff0`
- **Related:** ADR-010 (Cursor My Machines worker), **ADR-014 (new, drafted by this work)**, PR #43, PR #45, PR #44 (pre-public checklist in `TODO.md`)
- **Process:** superpowers `brainstorming` → this spec → `writing-plans` (companion plan:
  `docs/superpowers/plans/2026-10-18-cursor-agents-remove-hpa-plan.md`)
- **Location:** committed in the implementation PR as
  `docs/superpowers/specs/2026-10-18-cursor-agents-remove-hpa-design.md` (this file) and
  `docs/superpowers/plans/2026-10-18-cursor-agents-remove-hpa-plan.md` (Vitaly, 2026-10-18). This
  follows the pattern of the existing `2026-10-18-examples-complete-sops-*` docs.

## 1. Goal

Item 3 of the "Before making the repository public" checklist (PR #44, `TODO.md`):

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
  - `examples/complete` and `terraform-dr`: `module.k8s.module.cursor_self_hosted_agents.kubernetes_horizontal_pod_autoscaler_v1.cursor_agent[0]`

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
| `terraform-dr/main.tf` + `variables.tf` | `module "k8s" { source = "../terraform" }`; passes the whole object; own copy of the object variable | type lines 328–329, default lines 342–343 | Neon `pg`; workers disabled in DR per ADR-010 |
| `terraform-dr/terraform.enc.tfvars` | SOPS-encrypted | unknown | — |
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
- PR #45 (merged 2026-10-11, no CI, no Code Checker review): `~/.cursor` on a PVC subPath. As of
  the room chat, it is applied to k3d only and not yet through `terraform/`.
- PR #44 (open): adds the pre-public checklist containing this task.
- **Planned, not yet in the repo:** Coder's PR to give dev a separate worker pool with its own
  `CURSOR_API_KEY` (and an ADR-010 addendum), after k3d workers were seen registering under the
  same names as the real ones. It will also touch the module interface, so the two PRs must be
  sequenced (§7).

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
4. **Scale-up is slow and costly.** Each new ordinal gets its own fresh 50 GiB `local-path` PVC,
   runs the init `chown`, clones k8s-homelab and dotfiles, runs `devbox install`, and starts DinD.
   The startup probe allows up to about 155 s, real cold starts are minutes, and the DinD graph is
   rebuilt. By the time it registers, the CPU spike that triggered it is over.
5. **PVCs are retained on scale-down** (README "PVC Garbage Collection"), so HPA churn leaves
   orphan volumes on node disk.
6. **Each replica is a separately named machine** (`homelab-cursor-agent-<env>-<n>`). Machines
   appearing and disappearing on their own is confusing in the Cursor UI and in room
   conversations. See the sandbox-0/1/2 confusion during the PR #45 rollout.
7. **It depends on metrics-server,** which `AGENTS.md` notes is not installed on
   `terraform-talos/`. Without it the HPA sits in `FailedGetResourceMetric`, which is noise.
8. **The `null`-replicas branch adds coupling** (`enable_hpa`, a ternary in `spec.replicas`, a
   dead `replica_count` ternary, `machine_names` drifting from reality).

## 4. Brainstorming record

Vitaly was not live during brainstorming, so each clarifying question was first answered from
the repo. His decisions of 2026-10-18 are recorded in §10.

| Question | Resolution |
| --- | --- |
| Keep any form of autoscaling? | No. Vitaly: "serves no purpose". ADR-010 already defers real (queue-based) autoscaling. |
| Who consumes the module? | Only in-repo roots (§2.4), all via local `source`. No external or registry consumers. |
| Is the repo public yet? | No, it is private. Breaking the module API now costs nothing outside this repo. |
| Terraform / OpenTofu? | Terraform only: `devbox.json` `terraform@1.15.0`, module `required_version >= 1.15.0`, CI `hashicorp/setup-terraform@v3`. No OpenTofu anywhere. |
| Is there module CI? | No. The only Terraform workflow is `dr-test.yaml` (manual `workflow_dispatch`, failing since 2026-10-09). There is no tflint config and no `terraform test` for this module. |
| Does live state contain an HPA? | Plaintext configs: no. Prod and DR tfvars are encrypted, so unknown. Vitaly chose not to pursue this up front; the rollout reads the live count (plan Task 4, Step 1). |
| Field name? | `replicas` (Vitaly approved). |
| How to record the decision? | A **new ADR-014**, not an ADR-010 amendment (Vitaly). |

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
  `terraform/terraform.enc.tfvars` (and the DR one, if it sets the object) must be edited with SOPS
  in the same rollout.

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

Outputs: unchanged names. `machine_names` uses `range(var.config.replicas)`.

### 5.2 Module internals (`main.tf`)

- `locals`: drop `enable_hpa`; `replica_count = local.deploy ? var.config.replicas : 0`.
- STS: `replicas = local.replica_count`. Preconditions use `var.config.replicas` (`>= 1` and pod
  name length for ordinal `replicas - 1`).
- Delete `resource "kubernetes_horizontal_pod_autoscaler_v1" "cursor_agent"` and its comment.
- **No `removed` block, no `moved` block.** See §6.2.

### 5.3 Callers

- `terraform/variables.tf`: same object change in type and default.
- `terraform/cursor-self-hosted-agents.tf`: map `replicas = var.cursor_self_hosted_agents_config.replicas`.
- `terraform-dr/variables.tf`: same object change, because the DR object is passed straight into
  `terraform/`'s variable and the shapes must match.
- `examples/complete/main.tf`: `replicas = 1`.
- `terraform/terraform.enc.tfvars` (and `terraform-dr/terraform.enc.tfvars` if it sets the object):
  SOPS edit by Vitaly. Replace the two keys with `replicas = <current live count>`.

### 5.4 Docs

- Module `README.md`: the `config` table gets one `replicas` row ("Fixed number of worker pods
  (one My Machines registration and one PVC each). No autoscaling."). Add a short "Scaling" note:
  change `replicas` and apply; scale-down removes the highest ordinals first and keeps their PVCs.
- **New ADR-014**, `docs/decisions/ADR-014-cursor-agents-remove-hpa.md`, status `Proposed`, in
  the repo's ADR format (Status / Date / Context / Decision / Alternatives Considered /
  Consequences, like ADR-012). It records the decision, the rationale (§3), the rejected
  approaches (§4.1 B/C plus "better metric") and the rollout. On acceptance it supersedes ADR-010
  Decision 4. Full text is in plan Task 2.
  - Number check (GitHub, 2026-10-18): `master` has ADR-001…ADR-012. Open PR #42 adds ADR-013
    (Homepage). No open branch has ADR-014, so **014** is the next free number. Caveat: open PR
    #36 adds a *second* `ADR-012-node-image-refresh.md`, which collides with master's ADR-012. If
    #36 is renumbered before this PR merges, re-check that 014 is still free.
- ADR-010: **only a one-line cross-reference** appended to its Status paragraph:
  "Decision 4 (replica bounds / HPA) superseded by ADR-014 once accepted". No other ADR-010 edits.
  Its HPA wording stays as history.
- `AGENTS.md`: no change (the generic HPA row stays valid).
- `TODO.md` (PR #44 branch): tick the item once this lands, if #44 is merged first.

### 5.5 Tests (new, follows ADR-010 step 8 "prefer `terraform test` under the module")

- `terraform/modules/cursor-self-hosted-agents/tests/replicas.tftest.hcl` with
  `mock_provider "kubernetes" {}` and `command = plan`. No cluster or credentials needed.
- The module **cannot be the test root itself**. `local.deploy` depends on sensitive inputs, so
  every output is sensitive and Terraform rejects them as unmarked root outputs ("Output refers to
  sensitive values", reproduced on TF 1.15.0). Tests therefore run through a tiny harness root
  `tests/harness/main.tf` that calls `../..` and re-exports `nonsensitive()` outputs.
- Runs: (1) gate on, `replicas = 2` → `deploy == true`,
  `machine_names == ["homelab-cursor-agent-sandbox-0","homelab-cursor-agent-sandbox-1"]`;
  (2) `enabled = false` → `deploy == false`, `machine_names == []`.
- Prototyped on the box with TF 1.15.0 + kubernetes 2.38.0: the tests **fail** on current master
  ("attributes "replicas_max" and "replicas_min" are required") and **pass** with the change.
- STS `spec.replicas` cannot be asserted through the harness, because test assertions cannot
  reach child-module resources. It is covered by code review, the `rg` no-HPA check and the real
  k3d plan.

## 6. State impact

### 6.1 What `terraform plan` shows

| Live situation | Plan on the module after the change |
| --- | --- |
| `replicas_min == replicas_max` (every plaintext config, most likely prod too) | HPA was `count = 0`, so nothing in state. STS `replicas` was already `min`. **No changes** for the module, provided the new `replicas` equals the old `min`. |
| `replicas_max > replicas_min` (HPA exists) | `kubernetes_horizontal_pod_autoscaler_v1.cursor_agent[0]` **will be destroyed**. `kubernetes_stateful_set_v1.cursor_agent[0]` **updated in-place**: `spec[0].replicas` goes from the live value the HPA last set (computed attribute, read back on refresh) to `"<replicas>"`, and only if they differ. **No replacement**: `replicas` is not ForceNew and the StatefulSet name, selector and volumeClaimTemplate are unchanged, so PVCs and identities stay. |
| `enabled = false` / gate not passing | No module resources either way. No changes. |

The **risk** is in the second row. If the new `replicas` is lower than the live pod count, the
StatefulSet terminates the highest ordinals (60 s grace) and any agent sessions on them. Their PVCs
are retained. To avoid it, set `replicas` to the live count from `kubectl get sts` (plan Task 4),
or drain those machines first.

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
and `terraform-dr` the outputs belong to a child module, so it does not trigger. If prod really
runs `terraform -chdir=terraform plan`, prod plans fail today, independent of this spec. This
change does not fix it (out of scope). The prod verification step depends on knowing how prod is
actually planned. Vitaly chose not to answer that up front, so the plan handles it at
rollout time (Task 4, Step 3 stops and reports if the error appears). A follow-up fix would wrap the gate booleans and names in
`nonsensitive()` inside the module outputs, or mark the root outputs `sensitive = true`.

## 7. Compatibility and sequencing

- Breaking for any caller passing `replicas_min` / `replicas_max` **without** `replicas`: `plan`
  fails with "attribute "replicas" is required". That is intended, because it forces the SOPS
  tfvars edit. Callers passing both are fine (extra attributes are dropped).
- All in-repo callers are updated in the same PR. The encrypted tfvars edit has to be in that PR
  too, or land before the next prod plan.
- **Sequencing with Coder's planned dev/prod worker-pool PR (recommended order, awaiting Vitaly's
  confirmation):** both edit `variables.tf` and the root object. **Land this HPA PR first** (smaller
  and mechanical), then rebase the pool PR onto `replicas`. If the pool PR lands first anyway,
  rebase this one and keep `replicas` per pool.

## 8. Verification

1. Static, per root: `terraform fmt -check -recursive` (repo root), `terraform validate` in
   `terraform/`, `terraform-dr/`, `examples/complete/` (`init -backend=false` is enough for
   validate).
2. Module tests: `terraform -chdir=terraform/modules/cursor-self-hosted-agents test` gives 2 passed.
3. No leftovers: `rg -n 'horizontal_pod_autoscaler|enable_hpa|replicas_min|replicas_max' terraform terraform-dr examples`
   returns nothing. In `docs/decisions/` the words appear only in ADR-010 (unchanged history plus
   the one-line cross-reference) and ADR-014.
4. k3d (`examples/complete`, local state): `terraform plan` shows **no changes** for
   `module.k8s.module.cursor_self_hosted_agents.*` when replicas stay at 1. If an HPA exists in
   that state: exactly one destroy (HPA) plus at most an in-place `replicas` update on the
   StatefulSet, with **0 to replace**.
5. After apply (each cluster): `kubectl get hpa -n cursor-agents` returns
   `No resources found`; `kubectl get sts -n cursor-agents -o jsonpath='{.items[*].spec.replicas}'`
   equals the configured `replicas`; the pods are `Running` with the same RESTARTS as before (no
   recreation if the count did not change); the worker shows up as `homelab-cursor-agent-<env>-0`
   in My Machines and a trivial agent run on it succeeds.
6. Prod: a reviewed `plan -out=` artifact (ADR-010 rule), targeted to the cursor module if
   preferred. **Apply only with Vitaly's approval.**

## 9. Out of scope

- Queue-based autoscaling (stays deferred: ADR-010, ADR-014).
- `persistentVolumeClaimRetentionPolicy`.
- Fixing the sensitive-outputs issue (§6.3).
- The dev/prod pool split.
- Re-verifying PR #45 on the real cluster.

## 10. Decisions (Vitaly, 2026-10-18) and remaining open item

| # | Topic | Decision |
| --- | --- | --- |
| 1–3 | Prod/DR replica values, how prod is planned, and the related pre-checks | Not pursued up front. The plan reads live state at rollout (Task 4, Step 1) and stops on the §6.3 error (Task 4, Step 3). |
| 4 | Field name | `replicas`, approved. |
| 5 | ADR edit style | A **new ADR-014** (`Proposed`). ADR-010 gets only a one-line cross-reference. |
| 6 | Order vs. Coder's dev/prod worker-pool PR | **Pending.** Recommended: this HPA PR lands first (§7). |
| 7 | Commit spec and plan | Yes: `docs/superpowers/specs/2026-10-18-cursor-agents-remove-hpa-design.md` and `docs/superpowers/plans/2026-10-18-cursor-agents-remove-hpa-plan.md`, in the implementation PR. |

Open for Vitaly: only item 6 (merge order). It does not block writing the code. It only decides
which PR rebases.

## 11. Spec self-review (re-run after Vitaly's decisions)

- Placeholders: none. Line numbers are against `7646ff0` and may shift by ±2. Runtime values
  (live replica count) are read in the plan, not left as TBDs.
- Consistency: ADR handling is the same everywhere. §5.4, §8.3 and §10 say "new ADR-014 + one-line
  ADR-010 cross-reference", and no amendment of the ADR-010 body remains anywhere. Approach A runs
  through §5–§8, and plain deletion in §5.2 matches §6.2 and ADR-014 Decision 5. Paths match the
  committed locations.
- Scope: one module, its 3 caller roots, README, ADR-014, the ADR-010 cross-reference, tests, and
  the spec and plan docs. One plan is enough.
- Ambiguity: "remove HPA" means removing the resource **and** the min/max interface. `replicas` is
  required (not optional) on purpose. The merge order is explicitly marked "recommended, pending".
