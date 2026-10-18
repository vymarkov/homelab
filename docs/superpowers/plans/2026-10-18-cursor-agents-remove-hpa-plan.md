# Remove the cursor-agents HPA: Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Delete the HorizontalPodAutoscaler from `terraform/modules/cursor-self-hosted-agents` and replace the `replicas_min` / `replicas_max` interface with one fixed `replicas` count, across every in-repo caller, with tests and docs.

**Architecture:** Approach A from the spec (`docs/superpowers/specs/2026-10-18-cursor-agents-remove-hpa-design.md`). The decision is recorded in a new ADR-014 (`Proposed`); ADR-010 only gets a one-line cross-reference. This is a breaking module input change: `config.replicas` is a required number, the HPA resource is plain-deleted (no `removed`/`moved` blocks), and all callers (`terraform/`, `terraform-dr/`, `examples/complete/`) plus the SOPS tfvars are updated in one PR. A new plan-only `terraform test` (mock kubernetes provider, run through a harness root) guards the new interface.

**Tech Stack:** Terraform 1.15.0 (devbox), `hashicorp/kubernetes` 2.38.0 (lock files), SOPS + age, k3d (`examples/complete`), kubectl.

## Global Constraints

- Terraform only (no OpenTofu). Module `required_version = ">= 1.15.0"`; run commands via `devbox run -- terraform ...` (or a local `terraform` 1.15.x).
- Base branch `master`. Work on a feature branch. **Merge, apply and any prod plan only after Vitaly approves** (room rule: "Мердж і apply тільки після апруву Віталія").
- New input field name: `replicas` (type `number`, **required** in the object, default object value `1`). No optional() fallback.
- Do not add `removed` or `moved` blocks.
- Do not change StatefulSet name, selector, `volume_claim_template` or anything that forces replacement.
- Never print or commit decrypted secrets. Encrypted files are edited only with `sops <file>`.
- Docs language: English (repo convention). Never Russian.
- ADR handling (Vitaly, 2026-10-18): **new** `docs/decisions/ADR-014-cursor-agents-remove-hpa.md`, Status `Proposed`. ADR-010 gets **one line only** (a cross-reference in its Status section). No other ADR-010 edits.
- Spec and plan are committed in the same PR at `docs/superpowers/specs/2026-10-18-cursor-agents-remove-hpa-design.md` and `docs/superpowers/plans/2026-10-18-cursor-agents-remove-hpa-plan.md`.
- Merge order (recommended, Vitaly's confirmation pending): this PR merges **before** Coder's dev/prod worker-pool PR, and the pool PR rebases onto `replicas`.
- Do not commit `terraform/modules/cursor-self-hosted-agents/.terraform.lock.hcl` or `.terraform/` created by running tests in the module directory.
- Line numbers below are against `master` @ `7646ff0`; may be off by ±2 — match on content.

## File Structure

| Path | Action | Responsibility |
| --- | --- | --- |
| `terraform/modules/cursor-self-hosted-agents/main.tf` | Modify | Drop `enable_hpa`, simplify `replica_count`, fixed STS `replicas`, preconditions on `replicas`, delete HPA resource |
| `terraform/modules/cursor-self-hosted-agents/variables.tf` | Modify | `config.replicas` replaces `replicas_min`/`replicas_max` |
| `terraform/modules/cursor-self-hosted-agents/outputs.tf` | Modify | `machine_names` over `config.replicas` |
| `terraform/modules/cursor-self-hosted-agents/README.md` | Modify | Inputs table + new "Scaling" section |
| `terraform/modules/cursor-self-hosted-agents/tests/harness/main.tf` | Create | Test-only root that calls the module and exposes non-sensitive outputs |
| `terraform/modules/cursor-self-hosted-agents/tests/replicas.tftest.hcl` | Create | Plan-only tests with `mock_provider "kubernetes"` |
| `terraform/variables.tf` | Modify | Root object type + default |
| `terraform/cursor-self-hosted-agents.tf` | Modify | Pass `replicas` |
| `terraform-dr/variables.tf` | Modify | DR copy of the object type + default |
| `examples/complete/main.tf` | Modify | Literal `replicas = 1` |
| `terraform/terraform.enc.tfvars`, `terraform-dr/terraform.enc.tfvars` | Modify (SOPS, Vitaly) | Replace old keys with `replicas` if present |
| `docs/decisions/ADR-014-cursor-agents-remove-hpa.md` | Create | New ADR (Proposed): fixed replicas, HPA removed; supersedes ADR-010 Decision 4 on acceptance |
| `docs/decisions/ADR-010-cursor-my-machines-dind.md` | Modify (1 line) | Cross-reference to ADR-014 in Status |
| `docs/superpowers/specs/2026-10-18-cursor-agents-remove-hpa-design.md` | Create | This work's design spec |
| `docs/superpowers/plans/2026-10-18-cursor-agents-remove-hpa-plan.md` | Create | This plan |

---

### Task 1: Module + callers switch to fixed `replicas`, HPA deleted (TDD)

**Files:**
- Create: `terraform/modules/cursor-self-hosted-agents/tests/harness/main.tf`
- Create: `terraform/modules/cursor-self-hosted-agents/tests/replicas.tftest.hcl`
- Modify: `terraform/modules/cursor-self-hosted-agents/main.tf:7-8,90-95,107,334-357`
- Modify: `terraform/modules/cursor-self-hosted-agents/variables.tf:8,12-13,26-27`
- Modify: `terraform/modules/cursor-self-hosted-agents/outputs.tf:21`
- Modify: `terraform/modules/cursor-self-hosted-agents/README.md:9,21-22` (+ new section before "Deploy gate")
- Modify: `terraform/variables.tf:334,338-339,352-353`
- Modify: `terraform/cursor-self-hosted-agents.tf:12-13`
- Modify: `terraform-dr/variables.tf:324,328-329,342-343`
- Modify: `examples/complete/main.tf:75-76`

**Interfaces:**
- Consumes: nothing from other tasks.
- Produces: module input `var.config.replicas` (number, required, ≥ 1 when deployed); root inputs `var.cursor_self_hosted_agents_config.replicas` in `terraform/` and `terraform-dr/`. Outputs unchanged by name: `deploy` (bool), `enabled_incomplete` (bool), `namespace` (string|null), `machine_names` (list(string), length = `replicas` when deployed). Resource `kubernetes_horizontal_pod_autoscaler_v1.cursor_agent` no longer exists.

- [ ] **Step 1: Create the branch**

```bash
git switch master && git pull --ff-only
git switch -c refactor/cursor-agents-remove-hpa
```

- [ ] **Step 2: Write the failing tests — harness root**

Why a harness: the module cannot be the test root because `local.deploy` is derived from sensitive inputs, so its outputs are sensitive and Terraform rejects them as unmarked root outputs ("Output refers to sensitive values").

Create `terraform/modules/cursor-self-hosted-agents/tests/harness/main.tf`:

```hcl
# Test-only root for `terraform test`. The module cannot be the test root
# itself: local.deploy depends on sensitive inputs, so its outputs are
# sensitive and Terraform rejects them as unmarked root outputs.

variable "config" {
  type = any
}

variable "env" {
  type = string
}

variable "cursor_api_key" {
  type      = string
  sensitive = true
}

variable "github_pat" {
  type      = string
  sensitive = true
}

variable "github_username" {
  type = string
}

module "agents" {
  source = "../.."

  config          = var.config
  env             = var.env
  cursor_api_key  = var.cursor_api_key
  github_pat      = var.github_pat
  github_username = var.github_username
}

output "deploy" {
  value = nonsensitive(module.agents.deploy)
}

output "machine_names" {
  value = nonsensitive(module.agents.machine_names)
}
```

- [ ] **Step 3: Write the failing tests — test file**

Create `terraform/modules/cursor-self-hosted-agents/tests/replicas.tftest.hcl`:

```hcl
# Plan-only checks with a mocked kubernetes provider (no cluster needed).
# Run from this module directory: terraform init -backend=false && terraform test

mock_provider "kubernetes" {}

variables {
  env             = "sandbox"
  cursor_api_key  = "test-cursor-key"
  github_pat      = "test-pat"
  github_username = "test-user"
  config = {
    enabled            = true
    mode               = "my_machines"
    replicas           = 2
    image              = "ghcr.io/vymarkov/k8s-homelab/devcontainer:master"
    workspace_repo_url = "https://github.com/vymarkov/k8s-homelab.git"
    dotfiles_repo_url  = "https://github.com/vymarkov/dotfiles.git"
  }
}

run "fixed_replicas_when_deployed" {
  command = plan

  module {
    source = "./tests/harness"
  }

  assert {
    condition     = output.deploy
    error_message = "Deploy gate should pass with all secrets set."
  }

  assert {
    condition     = jsonencode(output.machine_names) == jsonencode(["homelab-cursor-agent-sandbox-0", "homelab-cursor-agent-sandbox-1"])
    error_message = "machine_names must list one name per configured replica."
  }
}

run "disabled_creates_nothing" {
  command = plan

  module {
    source = "./tests/harness"
  }

  variables {
    config = {
      enabled            = false
      mode               = "my_machines"
      replicas           = 1
      image              = "ghcr.io/vymarkov/k8s-homelab/devcontainer:master"
      workspace_repo_url = "https://github.com/vymarkov/k8s-homelab.git"
      dotfiles_repo_url  = "https://github.com/vymarkov/dotfiles.git"
    }
  }

  assert {
    condition     = !output.deploy && length(output.machine_names) == 0
    error_message = "enabled = false must not deploy workers."
  }
}
```

- [ ] **Step 4: Run the tests and confirm they fail on current code**

```bash
cd terraform/modules/cursor-self-hosted-agents
devbox run -- terraform init -backend=false
devbox run -- terraform test
```

Expected: `Failure! 0 passed, 1 failed, 1 skipped.` with
`The given value is not suitable for module.agents.var.config ... attributes "replicas_max" and "replicas_min" are required.`
(Note: `terraform init` must be re-run whenever a test file adds a new `module { source = ... }`; otherwise "Module not installed".)

- [ ] **Step 5: Implement — module `main.tf`**

```diff
--- a/terraform/modules/cursor-self-hosted-agents/main.tf
+++ b/terraform/modules/cursor-self-hosted-agents/main.tf
@@ -4,8 +4,7 @@
 locals {
   sts_name      = "cursor-agent-${var.env}"
   deploy        = var.config.mode == "my_machines" && var.config.enabled && var.cursor_api_key != "" && var.github_pat != "" && var.github_username != ""
-  replica_count = local.deploy ? (var.config.replicas_max > var.config.replicas_min ? var.config.replicas_min : var.config.replicas_min) : 0
-  enable_hpa    = local.deploy && var.config.replicas_max > var.config.replicas_min
+  replica_count = local.deploy ? var.config.replicas : 0
   pvc           = var.config.pvc != null ? var.config.pvc : { size = "50Gi", storage_class = "local-path" }
   # Plain JSON: kubernetes_secret_v1.data base64-encodes values for the API.
   github_dockerconfigjson = jsonencode({
@@ -87,12 +86,12 @@
 
   lifecycle {
     precondition {
-      condition     = var.config.replicas_max >= 1
-      error_message = "var.config.replicas_max must be >= 1 so the highest ordinal is not negative."
+      condition     = var.config.replicas >= 1
+      error_message = "var.config.replicas must be >= 1 so the highest ordinal is not negative."
     }
     precondition {
-      condition     = length("cursor-agent-${var.env}-${var.config.replicas_max - 1}") <= 63
-      error_message = "The pod name cursor-agent-${var.env}-${var.config.replicas_max - 1} must be at most 63 characters."
+      condition     = length("cursor-agent-${var.env}-${var.config.replicas - 1}") <= 63
+      error_message = "The pod name cursor-agent-${var.env}-${var.config.replicas - 1} must be at most 63 characters."
     }
   }
 
@@ -104,7 +103,7 @@
   spec {
     service_name = local.sts_name
 
-    replicas = local.enable_hpa ? null : local.replica_count
+    replicas = local.replica_count
 
     selector {
       match_labels = {
@@ -330,26 +329,3 @@
     }
   }
 }
-
-# HPA when max > min
-resource "kubernetes_horizontal_pod_autoscaler_v1" "cursor_agent" {
-  count = local.enable_hpa ? 1 : 0
-
-  metadata {
-    name      = local.sts_name
-    namespace = kubernetes_namespace_v1.cursor_agents[0].metadata[0].name
-  }
-
-  spec {
-    min_replicas = var.config.replicas_min
-    max_replicas = var.config.replicas_max
-
-    target_cpu_utilization_percentage = 80
-
-    scale_target_ref {
-      api_version = "apps/v1"
-      kind        = "StatefulSet"
-      name        = kubernetes_stateful_set_v1.cursor_agent[0].metadata[0].name
-    }
-  }
-}
```

- [ ] **Step 6: Implement — module `variables.tf` and `outputs.tf`**

```diff
--- a/terraform/modules/cursor-self-hosted-agents/variables.tf
+++ b/terraform/modules/cursor-self-hosted-agents/variables.tf
@@ -5,12 +5,11 @@
 # Root config object (knobs) — mirrors the root variable shape
 # ---------------------------------------------------------------------------
 variable "config" {
-  description = "Cursor self-hosted agents configuration (knobs: mode, replicas, image, namespace, PVC)"
+  description = "Cursor self-hosted agents configuration (knobs: mode, fixed replica count, image, namespace, PVC)"
   type = object({
     enabled            = bool
     mode               = string
-    replicas_min       = number
-    replicas_max       = number
+    replicas           = number
     image              = string
     workspace_repo_url = string
     dotfiles_repo_url  = string
@@ -23,8 +22,7 @@
   default = {
     enabled            = false
     mode               = "my_machines"
-    replicas_min       = 1
-    replicas_max       = 1
+    replicas           = 1
     image              = "ghcr.io/vymarkov/k8s-homelab/devcontainer:master"
     workspace_repo_url = "https://github.com/vymarkov/k8s-homelab.git"
     dotfiles_repo_url  = "https://github.com/vymarkov/dotfiles.git"
```

```diff
--- a/terraform/modules/cursor-self-hosted-agents/outputs.tf
+++ b/terraform/modules/cursor-self-hosted-agents/outputs.tf
@@ -18,5 +18,5 @@
 
 output "machine_names" {
   description = "List of My Machines machine names (homelab-<sts>-<ordinal>)"
-  value       = local.deploy ? [for i in range(var.config.replicas_min) : "homelab-${local.sts_name}-${i}"] : []
+  value       = local.deploy ? [for i in range(var.config.replicas) : "homelab-${local.sts_name}-${i}"] : []
 }
```

- [ ] **Step 7: Run the module tests — expect pass**

```bash
cd terraform/modules/cursor-self-hosted-agents
devbox run -- terraform test
```

Expected:
```
tests/replicas.tftest.hcl... in progress
  run "fixed_replicas_when_deployed"... pass
  run "disabled_creates_nothing"... pass
tests/replicas.tftest.hcl... tearing down
tests/replicas.tftest.hcl... pass

Success! 2 passed, 0 failed.
```

- [ ] **Step 8: Update the callers**

```diff
# examples/complete/main.tf
--- a/examples/complete/main.tf
+++ b/examples/complete/main.tf
@@ -70,8 +70,7 @@
   cursor_self_hosted_agents_config = {
     enabled            = true
     mode               = "my_machines"
-    replicas_min       = 1
-    replicas_max       = 1
+    replicas           = 1
     image              = "ghcr.io/vymarkov/k8s-homelab/devcontainer:master"
     workspace_repo_url = "https://github.com/vymarkov/k8s-homelab.git"
     dotfiles_repo_url  = "https://github.com/vymarkov/dotfiles.git"
# terraform/cursor-self-hosted-agents.tf
--- a/terraform/cursor-self-hosted-agents.tf
+++ b/terraform/cursor-self-hosted-agents.tf
@@ -7,8 +7,7 @@
   config = {
     enabled            = var.cursor_self_hosted_agents_config.enabled
     mode               = var.cursor_self_hosted_agents_config.mode
-    replicas_min       = var.cursor_self_hosted_agents_config.replicas_min
-    replicas_max       = var.cursor_self_hosted_agents_config.replicas_max
+    replicas           = var.cursor_self_hosted_agents_config.replicas
     image              = var.cursor_self_hosted_agents_config.image
     workspace_repo_url = var.cursor_self_hosted_agents_config.workspace_repo_url
     dotfiles_repo_url  = var.cursor_self_hosted_agents_config.dotfiles_repo_url
# terraform/variables.tf
--- a/terraform/variables.tf
+++ b/terraform/variables.tf
@@ -331,12 +331,11 @@
 # ============================================================================
 
 variable "cursor_self_hosted_agents_config" {
-  description = "Cursor self-hosted agents configuration (knobs: mode, replicas, image, namespace, PVC)"
+  description = "Cursor self-hosted agents configuration (knobs: mode, fixed replica count, image, namespace, PVC)"
   type = object({
     enabled            = bool
     mode               = string
-    replicas_min       = number
-    replicas_max       = number
+    replicas           = number
     image              = string
     workspace_repo_url = string
     dotfiles_repo_url  = string
@@ -349,8 +348,7 @@
   default = {
     enabled            = false
     mode               = "my_machines"
-    replicas_min       = 1
-    replicas_max       = 1
+    replicas           = 1
     image              = "ghcr.io/vymarkov/k8s-homelab/devcontainer:master"
     workspace_repo_url = "https://github.com/vymarkov/k8s-homelab.git"
     dotfiles_repo_url  = "https://github.com/vymarkov/dotfiles.git"
# terraform-dr/variables.tf
--- a/terraform-dr/variables.tf
+++ b/terraform-dr/variables.tf
@@ -321,12 +321,11 @@
 
 # Cursor My Machines self-hosted agents (ADR-010) — keep disabled in DR
 variable "cursor_self_hosted_agents_config" {
-  description = "Cursor self-hosted agents configuration (knobs: mode, replicas, image, namespace, PVC)"
+  description = "Cursor self-hosted agents configuration (knobs: mode, fixed replica count, image, namespace, PVC)"
   type = object({
     enabled            = bool
     mode               = string
-    replicas_min       = number
-    replicas_max       = number
+    replicas           = number
     image              = string
     workspace_repo_url = string
     dotfiles_repo_url  = string
@@ -339,8 +338,7 @@
   default = {
     enabled            = false
     mode               = "my_machines"
-    replicas_min       = 1
-    replicas_max       = 1
+    replicas           = 1
     image              = "ghcr.io/vymarkov/k8s-homelab/devcontainer:master"
     workspace_repo_url = "https://github.com/vymarkov/k8s-homelab.git"
     dotfiles_repo_url  = "https://github.com/vymarkov/dotfiles.git"
```

- [ ] **Step 9: Update the module README**

```diff
--- a/terraform/modules/cursor-self-hosted-agents/README.md
+++ b/terraform/modules/cursor-self-hosted-agents/README.md
@@ -6,7 +6,7 @@
 
 | Name | Description | Type | Default | Required |
 |------|-------------|------|---------|----------|
-| `config` | Configuration knobs (mode, replicas, image, namespace, PVC) | `object` | See below | no |
+| `config` | Configuration knobs (mode, fixed replica count, image, namespace, PVC) | `object` | See below | no |
 | `cursor_api_key` | Personal Cursor API key for My Machines worker authentication | `string` | `""` | yes (when enabled) |
 | `env` | Environment identifier; used in the StatefulSet and pod name | `string` | — | yes |
 | `github_pat` | GitHub PAT for private git clone and GHCR pull | `string` | `""` | yes (when enabled) |
@@ -18,8 +18,7 @@
 |-------|-------------|---------|
 | `enabled` | Deploy gate — `false` = no resources | `false` |
 | `mode` | Must be `"my_machines"` (v1 only) | `"my_machines"` |
-| `replicas_min` | Minimum replicas | `1` |
-| `replicas_max` | Maximum replicas | `1` |
+| `replicas` | Fixed number of worker pods (one My Machines registration and one PVC each). No autoscaling. | `1` |
 | `image` | Worker container image | `ghcr.io/vymarkov/k8s-homelab/devcontainer:master` |
 | `workspace_repo_url` | k8s-homelab repo clone URL | `https://github.com/vymarkov/k8s-homelab.git` |
 | `dotfiles_repo_url` | Dotfiles repo clone URL | `https://github.com/vymarkov/dotfiles.git` |
@@ -59,6 +58,14 @@
 (kubelet also creates missing subPaths as root). Dev Container named-volume
 persistence of `~/.cursor` does not apply in this pod.
 
+## Scaling
+
+The worker count is fixed: set `config.replicas` and apply. There is no
+HorizontalPodAutoscaler. CPU is not a useful signal for long-lived agent
+sessions, and HPA scale-in would kill whichever ordinal is highest,
+mid-session. Scale-down removes the highest ordinals first and keeps their
+PVCs (see PVC Garbage Collection).
+
 ## Deploy gate
 
 Resources are created only when **all** of these are true:
```

- [ ] **Step 10: Static checks on every root + leftover scan**

```bash
cd "$(git rev-parse --show-toplevel)"
devbox run -- terraform fmt -check -recursive terraform terraform-dr examples
for d in terraform terraform-dr examples/complete; do
  devbox run -- terraform -chdir="$d" init -backend=false -input=false >/dev/null
  devbox run -- terraform -chdir="$d" validate
done
rg -n 'horizontal_pod_autoscaler|enable_hpa|replicas_min|replicas_max' terraform terraform-dr examples || echo "clean"
```

Expected: `fmt` prints nothing and exits 0; each `validate` prints `Success! The configuration is valid.`; `rg` prints `clean`.
(`init -backend=false` keeps the Neon `pg` backend and the k3d local state untouched. If `examples/complete` init needs the SOPS provider plugin only, that is fine — `validate` does not decrypt.)

- [ ] **Step 11: Remove test artefacts that must not be committed**

```bash
rm -rf terraform/modules/cursor-self-hosted-agents/.terraform \
       terraform/modules/cursor-self-hosted-agents/.terraform.lock.hcl
git status --short
```

Expected `git status --short` lists exactly: the 4 module files (M), `tests/` (??), `terraform/variables.tf`, `terraform/cursor-self-hosted-agents.tf`, `terraform-dr/variables.tf`, `examples/complete/main.tf` (M). Nothing else.

- [ ] **Step 12: Commit (local only; push/PR only when Vitaly asks)**

```bash
git add terraform/modules/cursor-self-hosted-agents/main.tf \
        terraform/modules/cursor-self-hosted-agents/variables.tf \
        terraform/modules/cursor-self-hosted-agents/outputs.tf \
        terraform/modules/cursor-self-hosted-agents/README.md \
        terraform/modules/cursor-self-hosted-agents/tests \
        terraform/variables.tf terraform/cursor-self-hosted-agents.tf \
        terraform-dr/variables.tf examples/complete/main.tf
git commit -m "refactor(agents): drop HPA, fixed replicas count for cursor workers"
```

---

### Task 2: ADR-014 (new), ADR-010 cross-reference, spec + plan docs

**Files:**
- Create: `docs/decisions/ADR-014-cursor-agents-remove-hpa.md`
- Modify: `docs/decisions/ADR-010-cursor-my-machines-dind.md` (Status section, +1 line)
- Create: `docs/superpowers/specs/2026-10-18-cursor-agents-remove-hpa-design.md`
- Create: `docs/superpowers/plans/2026-10-18-cursor-agents-remove-hpa-plan.md`

**Interfaces:**
- Consumes: field name `replicas`, test paths `tests/replicas.tftest.hcl` / `tests/harness/` from Task 1.
- Produces: documentation only. ADR-014 links to the spec and plan paths above, so all four files must land in the same PR.

- [ ] **Step 1: Re-check the ADR number is still free**

```bash
git fetch origin
git ls-tree --name-only origin/master docs/decisions/ | sort
for b in $(git branch -r --format='%(refname:short)' | grep -v HEAD); do
  git ls-tree --name-only "$b" docs/decisions/ 2>/dev/null | grep -E 'ADR-01[4-9]' | sed "s|^|$b: |"
done
```
Expected: master's highest is `ADR-012-argocd-pocket-id-oidc.md`, and `ADR-013` exists only on `origin/archy/adr-013-homepage-dashboard` (PR #42). No branch prints an `ADR-014`. If one does (for example PR #36's duplicate ADR-012 renumbered to 014), use the next free number and change it in the file name, the title, ADR-010's cross-reference, and the spec's §5.4/§10.

- [ ] **Step 2: Create `docs/decisions/ADR-014-cursor-agents-remove-hpa.md`** with exactly this content:

````markdown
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
````

- [ ] **Step 3: Add the one-line cross-reference to ADR-010**

In `docs/decisions/ADR-010-cursor-my-machines-dind.md`, add a new paragraph directly under the existing Status paragraph (whose last line is shown as context in the diff) and before `## Date`:

```diff
 reject bare `dockerd --data-root` / `.cursor/start-docker.sh`)
+
+Decision 4 (replica bounds / HPA) is superseded by [ADR-014](ADR-014-cursor-agents-remove-hpa.md) once accepted.
 
 ## Date
```

No other ADR-010 change.

- [ ] **Step 4: Add the spec and plan to the repo**

```bash
mkdir -p docs/superpowers/specs docs/superpowers/plans
DRAFTS=/workspace/specs   # where the reviewed drafts live (Grok Bot box); change if they were copied elsewhere
cp "$DRAFTS/2026-10-18-cursor-agents-remove-hpa-design.md" docs/superpowers/specs/
cp "$DRAFTS/2026-10-18-cursor-agents-remove-hpa-plan.md"   docs/superpowers/plans/
```

- [ ] **Step 5: Check**

```bash
git diff --stat origin/master -- docs/decisions/ADR-010-cursor-my-machines-dind.md
rg -n 'ADR-014' docs/decisions docs/superpowers
test -f docs/superpowers/specs/2026-10-18-cursor-agents-remove-hpa-design.md && test -f docs/superpowers/plans/2026-10-18-cursor-agents-remove-hpa-plan.md && echo docs-present
```
Expected: ADR-010 diff shows `1 file changed, 2 insertions(+)` (the blank line plus the cross-reference line). `rg` finds ADR-014's title, the ADR-010 cross-reference, and references in the spec and plan. Last line prints `docs-present`.

- [ ] **Step 6: Commit**

```bash
git add docs/decisions/ADR-014-cursor-agents-remove-hpa.md \
        docs/decisions/ADR-010-cursor-my-machines-dind.md \
        docs/superpowers/specs/2026-10-18-cursor-agents-remove-hpa-design.md \
        docs/superpowers/plans/2026-10-18-cursor-agents-remove-hpa-plan.md
git commit -m "docs(adr-014): fixed replica count for cursor agents, HPA removed"
```

---

### Task 3: SOPS tfvars (Vitaly or an agent holding the age key)

**Files:**
- Modify (encrypted): `terraform/terraform.enc.tfvars`
- Modify (encrypted, only if it sets the object): `terraform-dr/terraform.enc.tfvars`

**Interfaces:**
- Consumes: `replicas` field from Task 1.
- Produces: encrypted tfvars that satisfy the new required field.

- [ ] **Step 1: Read the live count first (read-only)** — against the prod kubecontext:

```bash
kubectl get hpa,sts -n cursor-agents -o wide
kubectl get sts -n cursor-agents -o jsonpath='{range .items[*]}{.metadata.name}={.spec.replicas}{"\n"}{end}'
```
Expected (most likely): `No resources found` for hpa; `cursor-agent-<env>=1`. Write the number down as `LIVE`.

- [ ] **Step 2: Edit with sops (opens $EDITOR, re-encrypts on save)**

```bash
sops terraform/terraform.enc.tfvars
```
Inside `cursor_self_hosted_agents_config = { ... }`:
```diff
-  replicas_min = <a>
-  replicas_max = <b>
+  replicas     = <LIVE>
```
Repeat for `terraform-dr/terraform.enc.tfvars` only if it contains `cursor_self_hosted_agents_config` (DR keeps `enabled = false`; use `replicas = 1`).
If the object is not set in a file at all, make no change there (the root default `replicas = 1` applies).

- [ ] **Step 3: Verify the edit decrypts to the new shape without printing secrets**

```bash
sops -d terraform/terraform.enc.tfvars | rg -n 'replicas' 
```
Expected: one line `replicas = <LIVE>`, no `replicas_min`/`replicas_max`.

- [ ] **Step 4: Commit**

```bash
git add terraform/terraform.enc.tfvars terraform-dr/terraform.enc.tfvars
git commit -m "chore(tfvars): cursor agents use fixed replicas"
```

---

### Task 4: Rollout verification (k3d first, then prod — apply only with Vitaly's approval)

**Files:** none (verification only).

**Interfaces:**
- Consumes: Tasks 1–3 on the branch (or merged `master`).
- Produces: evidence for the PR: plan excerpts + kubectl output.

- [ ] **Step 1: k3d plan (`examples/complete`, local state)**

```bash
cd "$(git rev-parse --show-toplevel)"
eval "$(just k3d-env)"
devbox run -- terraform -chdir=examples/complete init -input=false
devbox run -- terraform -chdir=examples/complete plan -var env=sandbox -out=/tmp/hpa-k3d.tfplan
devbox run -- terraform -chdir=examples/complete show -no-color /tmp/hpa-k3d.tfplan | rg 'cursor_self_hosted_agents' || echo "no cursor changes"
```
Expected: `no cursor changes` (HPA was never in state with 1/1). If the old k3d state did have an HPA: exactly `module.k8s.module.cursor_self_hosted_agents.kubernetes_horizontal_pod_autoscaler_v1.cursor_agent[0] will be destroyed` plus at most `kubernetes_stateful_set_v1.cursor_agent[0] will be updated in-place` with only `~ replicas`; **`0 to replace`** for these addresses. Any `must be replaced` on the StatefulSet = stop.
(Changes in unrelated addresses are pre-existing drift — note them, don't fix here.)

- [ ] **Step 2: k3d apply and cluster checks** (k3d is disposable; still post the plan in the PR first)

```bash
devbox run -- terraform -chdir=examples/complete apply /tmp/hpa-k3d.tfplan
kubectl get hpa -n cursor-agents
kubectl get sts -n cursor-agents -o jsonpath='{range .items[*]}{.metadata.name}={.spec.replicas}/{.status.readyReplicas}{"\n"}{end}'
kubectl get pods -n cursor-agents
```
Expected: `No resources found in cursor-agents namespace.`; `cursor-agent-sandbox=1/1`; pod `cursor-agent-sandbox-0` `Running`, RESTARTS unchanged.
Caveat: k3d workers currently register with the same names as real workers (room finding); do not judge My Machines registration from k3d until the dev/prod pool split lands.

- [ ] **Step 3: Prod plan (read-only; reviewed artifact per ADR-010)** — Vitaly did not specify how prod is planned (spec §10 items 1–3), so use the command below if prod runs from `terraform/` directly. If prod runs through a wrapper root, use that root and prefix the target with `module.k8s.`:

```bash
devbox run -- terraform -chdir=terraform init -input=false
# Decrypts to an fd only (no plaintext file). Alternative: the repo's scripts/decrypt_secrets.sh — never commit plaintext.
devbox run -- terraform -chdir=terraform plan -var-file=<(sops -d terraform/terraform.enc.tfvars) \
  -target=module.cursor_self_hosted_agents -out=/tmp/hpa-prod.tfplan
```
Expected: `No changes` for `module.cursor_self_hosted_agents` when `replicas = LIVE` and no HPA existed; otherwise exactly one HPA destroy + optional in-place `replicas` update, `0 to replace`.
Known pre-existing blocker: on TF 1.15.0 a root plan of `terraform/` fails with `Output refers to sensitive values` on `cursor_agents_*` outputs (spec §6.3). If hit, stop and report — fixing it is a separate change.

- [ ] **Step 4: Prod apply — only after Vitaly approves the plan** (Vitaly runs it, or explicitly delegates)

```bash
devbox run -- terraform -chdir=terraform apply /tmp/hpa-prod.tfplan
kubectl get hpa -n cursor-agents
kubectl get sts -n cursor-agents -o jsonpath='{range .items[*]}{.metadata.name}={.spec.replicas}/{.status.readyReplicas}{"\n"}{end}'
kubectl get pods -n cursor-agents -o wide
```
Expected: no HPA; `<sts>=LIVE/LIVE`; pods Running with unchanged RESTARTS; the worker(s) `homelab-cursor-agent-<env>-<n>` show as connected in My Machines and a trivial agent run (`whoami`, `bash -c 'just'`) succeeds.

- [ ] **Step 5: Close out** — tick the `TODO.md` item (PR #44 branch or master once merged): `- [x] Refactor terraform/modules/cursor-self-hosted-agents to remove the HPA, which serves no purpose`. Before merging, confirm the merge order with Vitaly: this PR first, then Coder's dev/prod worker-pool PR rebases onto `replicas` (recommended; pending). ADR-014 stays `Proposed` until Vitaly accepts it after the prod rollout.

---

## Self-review (re-run after Vitaly's decisions of 2026-10-18)

1. **Spec coverage:** §5.1–5.3 (interface, internals, callers) → Task 1. §5.4 docs: module README → Task 1 Step 9; ADR-014 + ADR-010 one-liner → Task 2 Steps 1–3; `AGENTS.md` intentionally unchanged; `TODO.md` → Task 4 Step 5. §5.5 tests → Task 1 Steps 2–7. §6 state impact → Task 3 Step 1 + Task 4 Steps 1/3. §7 compatibility and merge order → Task 3, Global Constraints, Task 4 Step 5. §8 verification items 1–6 → Task 1 Step 10, Task 4. §10 item 7 (commit spec/plan) → Task 2 Step 4. No gaps.
2. **Placeholders:** `<LIVE>`, `<a>/<b>`, `<env>` are runtime values (read in Task 3 Step 1 or from `var.env`). `DRAFTS` in Task 2 Step 4 is set explicitly to the drafts' location. No "TBD", "add tests" or "similar to Task N". The old ADR-010 amendment task is gone, and no step edits the ADR-010 body beyond one line.
3. **Consistency:** the ADR number (014), the file name `ADR-014-cursor-agents-remove-hpa.md`, the field `replicas`, the harness module `agents`, the test file `tests/replicas.tftest.hcl`, and the doc paths (`...-design.md`, `...-plan.md`) are identical in the spec, the plan and the ADR. The ADR text in Task 2 Step 2 is byte-identical to the standalone draft. Test and module diffs were prototyped on TF 1.15.0 + kubernetes 2.38.0: red on master, green after the change, `terraform fmt -check` clean.
