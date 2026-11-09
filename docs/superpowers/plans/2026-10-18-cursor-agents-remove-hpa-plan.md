# Remove the cursor-agents HPA: Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Delete the HorizontalPodAutoscaler from `terraform/modules/cursor-self-hosted-agents` and replace the `replicas_min` / `replicas_max` interface with one fixed `replicas` count, across every in-repo caller, with tests and docs.

**Architecture:** Approach A from the design (`docs/superpowers/specs/2026-10-18-cursor-agents-remove-hpa-design.md`), decided in ADR-014 (`docs/decisions/ADR-014-cursor-agents-remove-hpa.md`, `Proposed`). The design, this plan, ADR-014 **and the implementation land together in PR #46** (https://github.com/vymarkov/k8s-homelab/pull/46, branch `archy/adr-014-remove-hpa`; Tasks 1–2 are done there in `bb760da` and `df6fb54`). The change is a breaking module input change (`config.replicas` is a required whole number ≥ 0), the HPA plain-deleted (no `removed` / `moved` blocks), and all callers (`terraform/`, `examples/disaster-recovery/`, `examples/complete/`) updated together. The SOPS tfvars follow a zero-downtime order around the merge (Task 3). A new plan-only `terraform test` (mock kubernetes provider, run through a harness root) guards the interface.

**Tech Stack:** Terraform 1.15.0 (devbox), `hashicorp/kubernetes` 2.38.0 (lock files), SOPS + age, k3d (`examples/complete`), kubectl.

## Global Constraints

- Terraform only (no OpenTofu). Module `required_version = ">= 1.15.0"`; run via `devbox run -- terraform ...` (or a local `terraform` 1.15.x).
- Base branch `master`. All work is in PR #46 (branch `archy/adr-014-remove-hpa`): design, plan, ADR-014 and the implementation. There is no separate code PR. **Merge, any prod plan and any apply only with the repo owner's explicit approval.**
- **Zero-downtime tfvars order (Task 3):** (1) **before merge**, the owner adds `replicas = <live count>` with `sops` to `terraform/terraform.enc.tfvars` and `examples/disaster-recovery/terraform.enc.tfvars`, next to the old keys (TF 1.15 silently ignores the extra attribute on current `master`); (2) merge #46; (3) remove the old keys later. Skipping (1) makes the **whole** prod and DR plan fail after merge, not just the workers.
- Input field: `replicas`, type `number`, **required** in the object, default object value `1`, must be a whole number `>= 0` (`0` pauses workers and keeps PVCs). No optional() fallback.
- Do not add `removed` or `moved` blocks. Do not change StatefulSet name, selector, `volume_claim_template` or anything that forces replacement.
- Never print or commit decrypted secrets. Encrypted files are edited only with `sops <file>`.
- **Every kubectl command names its cluster explicitly**: `--context "$PROD_CTX"` for prod, `--kubeconfig "$K3D_KUBECONFIG"` for k3d. Never rely on the current context (after `just k3d-env`, `KUBECONFIG` points at k3d).
- **ADR-014 does not fix the dev/prod worker name collision.** k3d (`examples/complete`, `env = "sandbox"`) registers the same `homelab-cursor-agent-sandbox-<n>` names as the real workers. Until the separate dev worker pool (own `CURSOR_API_KEY`) lands: k3d is **plan-only** in this work; prod verification is by `kubectl --context`, pod logs and the `machine_names` / `replicas` outputs, never by "it shows in My Machines" alone.
- Merge order (recommended; owner's confirmation pending): PR #46 merges before the dev worker-pool PR, which rebases onto `replicas`. The pool PR does not wait for #46 if it is ready first; then #46 rebases instead.
- ADR handling: ADR-014 is added in PR #46, and the same PR adds the one-line ADR-010 cross-reference (`df6fb54`). ADR-014's "Implementation PR:" line already links #46. ADR-014 stays `Proposed` until verified on the real cluster (Task 4 Step 6).
- Do not commit `terraform/modules/cursor-self-hosted-agents/.terraform.lock.hcl` or `.terraform/` created by running tests in the module directory.
- Docs language: English (repo convention). Line numbers are against `master` @ `7646ff0` and may be off by ±2; match on content.

## File Structure

| Path | Action | Responsibility |
| --- | --- | --- |
| `terraform/modules/cursor-self-hosted-agents/main.tf` | Modify | Drop `enable_hpa`, simplify `replica_count`, fixed STS `replicas`, integer/≥0 + name-length preconditions, delete HPA resource |
| `terraform/modules/cursor-self-hosted-agents/variables.tf` | Modify | `config.replicas` replaces `replicas_min` / `replicas_max` |
| `terraform/modules/cursor-self-hosted-agents/outputs.tf` | Modify | `machine_names` over `config.replicas`; new `replicas` output (from the StatefulSet spec) |
| `terraform/modules/cursor-self-hosted-agents/README.md` | Modify | Inputs/outputs tables + "Scaling" section |
| `terraform/modules/cursor-self-hosted-agents/tests/harness/main.tf` | Create | Test-only root: calls the module, exposes non-sensitive outputs |
| `terraform/modules/cursor-self-hosted-agents/tests/replicas.tftest.hcl` | Create | Plan-only tests with `mock_provider "kubernetes"` |
| `terraform/variables.tf` | Modify | Root object type + default |
| `terraform/cursor-self-hosted-agents.tf` | Modify | Pass `replicas` |
| `examples/disaster-recovery/variables.tf` | Modify | DR copy of the object type + default |
| `examples/complete/main.tf` | Modify | Literal `replicas = 1` |
| `terraform/terraform.enc.tfvars`, `examples/disaster-recovery/terraform.enc.tfvars` | Modify (SOPS, owner) | Before merge: add `replicas` next to the old keys. After merge: remove the old keys (Task 3) |
| `docs/decisions/ADR-010-cursor-my-machines-dind.md` | Modify (+1 line) | Cross-reference to ADR-014 |
| `docs/decisions/ADR-014-cursor-agents-remove-hpa.md` | Modify (later, Task 4 Step 6) | Status → Accepted after real-cluster verification (the #46 link is already there) |

The design, this plan and ADR-014 are added in the same PR #46. Task 1 and Task 2 rows are done there; the SOPS tfvars and the ADR-014 status flip are not.

---

### Task 1: Module + callers switch to fixed `replicas`, HPA deleted (TDD) — DONE in PR #46 (`bb760da`)

> **Status:** done on branch `archy/adr-014-remove-hpa` (PR #46), commit `bb760da` ("refactor(agents): drop HPA, fixed replicas count for cursor workers"). The steps below are kept as the record of what that commit does. Step 1's branch is `archy/adr-014-remove-hpa` rather than a new branch.

**Files:**
- Create: `terraform/modules/cursor-self-hosted-agents/tests/harness/main.tf`
- Create: `terraform/modules/cursor-self-hosted-agents/tests/replicas.tftest.hcl`
- Modify: `terraform/modules/cursor-self-hosted-agents/main.tf:7-8,90-95,107,334-357`
- Modify: `terraform/modules/cursor-self-hosted-agents/variables.tf:8,12-13,26-27`
- Modify: `terraform/modules/cursor-self-hosted-agents/outputs.tf:21` (+ new output at end)
- Modify: `terraform/modules/cursor-self-hosted-agents/README.md:9,21-22,82` (+ new section before "Deploy gate")
- Modify: `terraform/variables.tf:334,338-339,352-353`
- Modify: `terraform/cursor-self-hosted-agents.tf:12-13`
- Modify: `examples/disaster-recovery/variables.tf:324,328-329,342-343`
- Modify: `examples/complete/main.tf:75-76`

**Interfaces:**
- Consumes: nothing from other tasks.
- Produces: module input `var.config.replicas` (number, required, whole, ≥ 0); root inputs `var.cursor_self_hosted_agents_config.replicas` in `terraform/` and `examples/disaster-recovery/`. Module outputs: `deploy` (bool), `enabled_incomplete` (bool), `namespace` (string|null), `machine_names` (list(string), length = `replicas` when deployed), **new** `replicas` (number; StatefulSet `spec.replicas`, `0` when the gate is closed). Resource `kubernetes_horizontal_pod_autoscaler_v1.cursor_agent` no longer exists.

- [x] **Step 1: Create the branch**

```bash
git switch master && git pull --ff-only
git switch -c refactor/cursor-agents-remove-hpa
```

- [x] **Step 2: Write the failing tests: harness root**

Why a harness: the module cannot be the test root. `local.deploy` is derived from sensitive inputs, so its outputs are sensitive and Terraform rejects them as unmarked root outputs ("Output refers to sensitive values").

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

output "replicas" {
  value = nonsensitive(module.agents.replicas)
}
```

- [x] **Step 3: Write the failing tests: test file**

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

  assert {
    condition     = output.replicas == 2
    error_message = "StatefulSet spec.replicas must equal config.replicas (no HPA-managed null)."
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
    condition     = !output.deploy && length(output.machine_names) == 0 && output.replicas == 0
    error_message = "enabled = false must not deploy workers."
  }
}

run "zero_replicas_pauses_workers" {
  command = plan

  module {
    source = "./tests/harness"
  }

  variables {
    config = {
      enabled            = true
      mode               = "my_machines"
      replicas           = 0
      image              = "ghcr.io/vymarkov/k8s-homelab/devcontainer:master"
      workspace_repo_url = "https://github.com/vymarkov/k8s-homelab.git"
      dotfiles_repo_url  = "https://github.com/vymarkov/dotfiles.git"
    }
  }

  assert {
    condition     = output.deploy && output.replicas == 0 && length(output.machine_names) == 0
    error_message = "replicas = 0 must keep the namespace/StatefulSet (and PVCs) but run no pods."
  }
}
```

- [x] **Step 4: Run the tests and confirm they fail on current code**

```bash
cd terraform/modules/cursor-self-hosted-agents
devbox run -- terraform init -backend=false
devbox run -- terraform test
```

Expected: `Failure! 0 passed, 1 failed, 2 skipped.` with
`The given value is not suitable for module.agents.var.config ... attributes "replicas_max" and "replicas_min" are required.`
(Re-run `terraform init` whenever a test file adds a new `module { source = ... }`, otherwise you get "Module not installed".)

- [x] **Step 5: Implement: module `main.tf`**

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
+      condition     = var.config.replicas >= 0 && floor(var.config.replicas) == var.config.replicas
+      error_message = "var.config.replicas must be a whole number >= 0 (0 pauses the workers and keeps their PVCs)."
     }
     precondition {
-      condition     = length("cursor-agent-${var.env}-${var.config.replicas_max - 1}") <= 63
-      error_message = "The pod name cursor-agent-${var.env}-${var.config.replicas_max - 1} must be at most 63 characters."
+      condition     = length("cursor-agent-${var.env}-${max(var.config.replicas - 1, 0)}") <= 63
+      error_message = "The pod name cursor-agent-${var.env}-${max(var.config.replicas - 1, 0)} must be at most 63 characters."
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

- [x] **Step 6: Implement: module `variables.tf` and `outputs.tf`**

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
@@ -18,5 +18,10 @@
 
 output "machine_names" {
   description = "List of My Machines machine names (homelab-<sts>-<ordinal>)"
-  value       = local.deploy ? [for i in range(var.config.replicas_min) : "homelab-${local.sts_name}-${i}"] : []
+  value       = local.deploy ? [for i in range(var.config.replicas) : "homelab-${local.sts_name}-${i}"] : []
+}
+
+output "replicas" {
+  description = "Replica count set on the worker StatefulSet (0 when the deploy gate is closed)"
+  value       = local.deploy ? tonumber(kubernetes_stateful_set_v1.cursor_agent[0].spec[0].replicas) : 0
 }
```

- [x] **Step 7: Run the module tests and expect a pass**

```bash
cd terraform/modules/cursor-self-hosted-agents
devbox run -- terraform test
```

Expected:
```
tests/replicas.tftest.hcl... in progress
  run "fixed_replicas_when_deployed"... pass
  run "disabled_creates_nothing"... pass
  run "zero_replicas_pauses_workers"... pass
tests/replicas.tftest.hcl... tearing down
tests/replicas.tftest.hcl... pass

Success! 3 passed, 0 failed.
```
Optional negative check: temporarily set `replicas = 1.5` in a scratch test. Plan fails with `var.config.replicas must be a whole number >= 0`. Delete the scratch file afterwards.

- [x] **Step 8: Update the callers**

```diff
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
--- a/examples/disaster-recovery/variables.tf
+++ b/examples/disaster-recovery/variables.tf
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
```

- [x] **Step 9: Update the module README**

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
@@ -59,6 +58,21 @@
 (kubelet also creates missing subPaths as root). Dev Container named-volume
 persistence of `~/.cursor` does not apply in this pod.
 
+## Scaling
+
+The worker count is fixed: set `config.replicas` (a whole number) and apply.
+There is no HorizontalPodAutoscaler (ADR-014). CPU is not a useful signal for
+long-lived agent sessions, and scale-in removes whichever ordinal is highest,
+even mid-session.
+
+- Scale-down removes the highest ordinals first. Their PVCs are retained, and
+  a later scale-up re-attaches them (see PVC Garbage Collection).
+- The pod has no `preStop` unregister hook, so a removed ordinal can stay
+  listed in My Machines as offline until Cursor expires it.
+- `replicas = 0` pauses the workers and keeps the namespace, Secrets and
+  PVCs. `enabled = false` instead destroys the namespace, and the PVCs
+  (worker checkouts and Docker graphs) go with it.
+
 ## Deploy gate
 
 Resources are created only when **all** of these are true:
@@ -78,6 +92,7 @@
 | `enabled_incomplete` | Non-blocking signal: enabled but secrets missing |
 | `namespace` | Worker namespace name |
 | `machine_names` | List of My Machines machine names |
+| `replicas` | Replica count set on the worker StatefulSet (`0` when the deploy gate is closed) |
 
 ## PVC Garbage Collection
 
```

- [x] **Step 10: Static checks on every root, plus a leftover scan (this is also the "HPA is gone" check, which the mock tests cannot express)**

```bash
cd "$(git rev-parse --show-toplevel)"
devbox run -- terraform fmt -check -recursive terraform examples/disaster-recovery examples
for d in terraform examples/disaster-recovery examples/complete; do
  devbox run -- terraform -chdir="$d" init -backend=false -input=false >/dev/null
  devbox run -- terraform -chdir="$d" validate
done
rg -n 'horizontal_pod_autoscaler|enable_hpa|replicas_min|replicas_max' terraform examples/disaster-recovery examples || echo "clean"
```

Expected: `fmt` prints nothing and exits 0. Each `validate` prints `Success! The configuration is valid.` `rg` prints `clean`.
(`init -backend=false` leaves the Neon `pg` backend and the k3d local state untouched.)

- [x] **Step 11: Remove test artefacts that must not be committed**

```bash
rm -rf terraform/modules/cursor-self-hosted-agents/.terraform \
       terraform/modules/cursor-self-hosted-agents/.terraform.lock.hcl
git status --short
```

Expected: `git status --short` lists exactly the 4 module files (M), `tests/` (??), `terraform/variables.tf`, `terraform/cursor-self-hosted-agents.tf`, `examples/disaster-recovery/variables.tf` and `examples/complete/main.tf` (M).

- [x] **Step 12: Commit (local; push and open the PR when the owner asks)**

```bash
git add terraform/modules/cursor-self-hosted-agents/main.tf \
        terraform/modules/cursor-self-hosted-agents/variables.tf \
        terraform/modules/cursor-self-hosted-agents/outputs.tf \
        terraform/modules/cursor-self-hosted-agents/README.md \
        terraform/modules/cursor-self-hosted-agents/tests \
        terraform/variables.tf terraform/cursor-self-hosted-agents.tf \
        examples/disaster-recovery/variables.tf examples/complete/main.tf
git commit -m "refactor(agents): drop HPA, fixed replicas count for cursor workers"
```

---

### Task 2: ADR-010 cross-reference — DONE in PR #46 (`df6fb54`)

> **Status:** done on branch `archy/adr-014-remove-hpa` (PR #46), commit `df6fb54` ("docs(adr-010): point Decision 4 at ADR-014"). The ADR-numbering check in Step 1 is repeated right before merge (Task 3, Step 4).

**Files:**
- Modify: `docs/decisions/ADR-010-cursor-my-machines-dind.md` (Status section, one added line)

**Interfaces:**
- Consumes: `docs/decisions/ADR-014-cursor-agents-remove-hpa.md` from the same PR #46.
- Produces: documentation only. Do **not** create or copy the design, plan or ADR-014. They are already in PR #46.

- [x] **Step 1: Confirm the ADR-014 number is not duplicated**

```bash
git fetch origin
git ls-tree --name-only origin/master docs/decisions/ | rg 'ADR-01[2-9]'
git ls-tree --name-only origin/archy/adr-014-remove-hpa docs/decisions/ | rg 'ADR-014'
```
Expected: no `ADR-014-*` on `master`, and only `ADR-014-cursor-agents-remove-hpa.md` on the PR branch. If another ADR-014 landed first (for example PR #36 or #42 renumbered), whichever PR merged last owns the renumber. If that is ADR-014 here, rename the file and fix the title and every `ADR-014` reference before continuing.

- [x] **Step 2: Add the cross-reference**

In `docs/decisions/ADR-010-cursor-my-machines-dind.md`, add a paragraph directly under the existing Status paragraph (its last line is the context line in the diff) and before `## Date`:

```diff
 reject bare `dockerd --data-root` / `.cursor/start-docker.sh`)
+
+Decision 4 (replica bounds / HPA) is superseded by [ADR-014](ADR-014-cursor-agents-remove-hpa.md) once accepted.
 
 ## Date
```

No other ADR-010 change.

- [x] **Step 3: Check**

```bash
git diff --stat -- docs/decisions/ADR-010-cursor-my-machines-dind.md
git status --short docs/superpowers docs/decisions/ADR-014-cursor-agents-remove-hpa.md
```
Expected: `1 file changed, 2 insertions(+)`. The second command prints nothing (design, plan and ADR-014 are untouched).

- [x] **Step 4: Commit**

```bash
git add docs/decisions/ADR-010-cursor-my-machines-dind.md
git commit -m "docs(adr-010): point Decision 4 at ADR-014"
```

---

### Task 3: SOPS tfvars, zero-downtime order around the merge (owner, holder of the age key)

**Files:**
- Modify (encrypted): `terraform/terraform.enc.tfvars`
- Modify (encrypted): `examples/disaster-recovery/terraform.enc.tfvars`

**Interfaces:**
- Consumes: `replicas` field from Task 1 (PR #46).
- Produces: encrypted tfvars that work with **both** the current `master` code and the PR #46 code, then (after merge) tfvars with only `replicas`.

**Why this order:** the PR #46 code makes `replicas` a required attribute of the root variable. If #46 merges while the encrypted tfvars still have only `replicas_min` / `replicas_max`, the **whole** prod and DR plan fails (`attribute "replicas" is required`), not just the worker resources. Terraform 1.15 silently drops extra object attributes from tfvars (checked: a root variable typed with only the old keys, given all three keys via `-var-file`, plans with no warning). So adding `replicas` next to the old keys first is safe for the old code, and leaving the old keys there for a while is safe for the new code.

- [ ] **Step 1: Pin the prod context and read the live count (read-only, before merge)**

```bash
kubectl config get-contexts             # pick the production cluster's context name
export PROD_CTX=<that context name>     # explicit; never the k3d context
kubectl --context "$PROD_CTX" get hpa,sts -n cursor-agents -o wide
kubectl --context "$PROD_CTX" get sts -n cursor-agents \
  -o jsonpath='{range .items[*]}{.metadata.name}={.spec.replicas}{"\n"}{end}'
```
Expected (most likely): `No resources found` for hpa and `cursor-agent-<env>=1`. Record the number as `LIVE`, and record the context name in the PR description.

- [ ] **Step 2: BEFORE merge, add `replicas` next to the old keys with sops (opens $EDITOR, re-encrypts on save)**

```bash
sops terraform/terraform.enc.tfvars
```
Inside `cursor_self_hosted_agents_config = { ... }`, **add** one line and keep the old keys:
```diff
   replicas_min = <a>
   replicas_max = <b>
+  replicas     = <LIVE>
```
Do the same in `examples/disaster-recovery/terraform.enc.tfvars` (`sops examples/disaster-recovery/terraform.enc.tfvars`). DR keeps `enabled = false`; use `replicas = 1`. If the DR file does not set `cursor_self_hosted_agents_config` at all, leave it alone (root default `replicas = 1`) and note that in the PR.

- [ ] **Step 3: Verify the shape without printing secrets, and that current code still plans**

```bash
sops -d terraform/terraform.enc.tfvars    | rg -n 'replicas'
sops -d examples/disaster-recovery/terraform.enc.tfvars | rg -n 'replicas'
```
Expected: `replicas_min`, `replicas_max` **and** `replicas = <LIVE>` (DR: `replicas = 1`). Only `rg` output is shown, never the whole file. Optionally, on current `master`, a prod plan (Task 4 Step 4 command) still shows no cursor changes, because the extra key is ignored.

- [ ] **Step 4: Commit and push before merge; re-check ADR numbering**

```bash
git add terraform/terraform.enc.tfvars examples/disaster-recovery/terraform.enc.tfvars
git commit -m "chore(tfvars): add cursor agents replicas next to old keys"
git fetch origin && git ls-tree --name-only origin/master docs/decisions/ | rg 'ADR-014'
```
Commit on the PR #46 branch, or on `master` ahead of #46. Both work because the current code ignores the extra key. Push only when the owner asks. The `ADR-014` check must print nothing; if another ADR-014 landed on `master` first, #46 owns the renumber (Task 2 Step 1).

- [ ] **Step 5: Merge PR #46 (owner's explicit approval only)**

Merge only after Steps 2–4 are on the branch or on `master`. Then run Task 4.

- [ ] **Step 6: Later, after Task 4 is verified, remove the old keys with sops**

```bash
sops terraform/terraform.enc.tfvars        # delete replicas_min / replicas_max
sops examples/disaster-recovery/terraform.enc.tfvars     # same, if present
sops -d terraform/terraform.enc.tfvars    | rg -n 'replicas'
sops -d examples/disaster-recovery/terraform.enc.tfvars | rg -n 'replicas'
```
```diff
-  replicas_min = <a>
-  replicas_max = <b>
   replicas     = <LIVE>
```
Expected: one line per file, `replicas = <LIVE>` (DR: `replicas = 1`). Plan again (Task 4 Step 4): no cursor changes. Commit separately:
```bash
git add terraform/terraform.enc.tfvars examples/disaster-recovery/terraform.enc.tfvars
git commit -m "chore(tfvars): drop cursor agents replicas_min/replicas_max"
```

---

### Task 4: Rollout verification (k3d plan-only, then prod with explicit context; apply only with owner approval)

**Files:** none until Step 6 (verification only).

**Interfaces:**
- Consumes: Tasks 1–2 (PR #46) and Task 3 Steps 1–5 (tfvars with `replicas` added, #46 merged), `PROD_CTX` from Task 3 Step 1. Task 3 Step 6 (removing the old keys) comes after this task.
- Produces: evidence for the PR (plan excerpts, before/after kubectl snapshots), then the ADR-014 status flip.

- [ ] **Step 1: k3d plan only (`examples/complete`, local state). No apply in this work, because k3d workers would register under the prod names.**

```bash
cd "$(git rev-parse --show-toplevel)"
export K3D_KUBECONFIG="$PWD/kubeconfig"            # same default as the justfile
export KUBE_CONFIG_PATH="$K3D_KUBECONFIG"           # the providers read this
devbox run -- terraform -chdir=examples/complete init -input=false
devbox run -- terraform -chdir=examples/complete plan -var env=sandbox -out=/tmp/hpa-k3d.tfplan
devbox run -- terraform -chdir=examples/complete show -no-color /tmp/hpa-k3d.tfplan | rg 'cursor_self_hosted_agents' || echo "no cursor changes"
```
Expected: `no cursor changes` (with 1/1 the HPA was never in state). If the k3d state does have an HPA: exactly `module.k8s.module.cursor_self_hosted_agents.kubernetes_horizontal_pod_autoscaler_v1.cursor_agent[0] will be destroyed`, plus at most `kubernetes_stateful_set_v1.cursor_agent[0] will be updated in-place` with only `~ replicas`, and **`0 to replace`** for these addresses. A `must be replaced` on the StatefulSet means stop. Note unrelated drift but don't fix it. Delete `/tmp/hpa-k3d.tfplan` without applying it.

- [ ] **Step 2: Pin the real prod root and command (fill in before running Step 4)**

In the PR description, record the exact root directory, backend and command used for prod. Design §6.3 shows a minimal root reproduction of `terraform/` fails at `plan` on TF 1.15.0 ("Output refers to sensitive values"), yet #43 was applied to prod. So confirm which root and Terraform version prod actually uses, instead of guessing. The commands below assume `terraform/` is the root. With a wrapper root, use its directory and prefix targets with `module.k8s.`.

- [ ] **Step 3: Before-snapshot on prod (read-only)**

```bash
kubectl --context "$PROD_CTX" get hpa -n cursor-agents
kubectl --context "$PROD_CTX" get sts,pods -n cursor-agents -o wide | tee /tmp/hpa-prod-before.txt
kubectl --context "$PROD_CTX" get pods -n cursor-agents \
  -o jsonpath='{range .items[*]}{.metadata.name} uid={.metadata.uid} restarts={.status.containerStatuses[?(@.name=="cursor-agent")].restartCount}{"\n"}{end}' \
  | tee -a /tmp/hpa-prod-before.txt
```

- [ ] **Step 4: Prod plan (read-only; reviewed artifact per ADR-010)**

```bash
# Decrypts to an fd only (no plaintext file); never commit plaintext tfvars.
devbox run -- terraform -chdir=terraform init -input=false
devbox run -- terraform -chdir=terraform plan -var-file=<(sops -d terraform/terraform.enc.tfvars) \
  -target=module.cursor_self_hosted_agents -out=/tmp/hpa-prod.tfplan
```
Expected: `No changes` for `module.cursor_self_hosted_agents` when `replicas = LIVE` and no HPA existed. Otherwise exactly one HPA destroy plus an optional in-place `replicas` update, with `0 to replace`. If the plan fails with `Output refers to sensitive values`, stop and report: that is the pre-existing issue from design §6.3 and gets its own fix.

- [ ] **Step 5: Prod apply (owner approves the plan; owner runs it or explicitly delegates), then checks against the right pods**

```bash
devbox run -- terraform -chdir=terraform apply /tmp/hpa-prod.tfplan
kubectl --context "$PROD_CTX" get hpa -n cursor-agents
kubectl --context "$PROD_CTX" get sts -n cursor-agents \
  -o jsonpath='{range .items[*]}{.metadata.name}={.spec.replicas}/{.status.readyReplicas}{"\n"}{end}'
kubectl --context "$PROD_CTX" get pods -n cursor-agents \
  -o jsonpath='{range .items[*]}{.metadata.name} uid={.metadata.uid} restarts={.status.containerStatuses[?(@.name=="cursor-agent")].restartCount}{"\n"}{end}'
kubectl --context "$PROD_CTX" logs -n cursor-agents cursor-agent-<env>-0 -c cursor-agent | rg 'Starting Cursor agent worker'
devbox run -- terraform -chdir=terraform output -json cursor_agents_machine_names
```
Expected:
- hpa: `No resources found in cursor-agents namespace.`
- StatefulSet: `cursor-agent-<env>=LIVE/LIVE`.
- Pods: same `uid` and `restarts` as in `/tmp/hpa-prod-before.txt`, so nothing was recreated.
- Log line: `Starting Cursor agent worker: homelab-cursor-agent-<env>-0`, matching the `machine_names` output.

My Machines can only be used as extra evidence, and only once you have confirmed that no k3d worker with the same name is running: `kubectl --kubeconfig "$K3D_KUBECONFIG" get pods -n cursor-agents` must show none, or the k3d cluster is stopped. Fixing the name collision for good is the dev worker-pool PR, not this work.

- [ ] **Step 6: Close out (separate small commit after verification, owner's approval)**

1. Flip ADR-014 to Accepted. Its "Implementation PR:" line already links https://github.com/vymarkov/k8s-homelab/pull/46, so only the Status changes:
```diff
 ## Status
 
-Proposed
+Accepted (verified on the production cluster YYYY-MM-DD, implementation PR #46)
```
(`YYYY-MM-DD` is the real verification date, filled in at this step.)
2. Tick the `TODO.md` item if the pre-public checklist (PR #44) has merged: `- [x] Refactor terraform/modules/cursor-self-hosted-agents to remove the HPA, which serves no purpose`.
3. Commit:
```bash
git add docs/decisions/ADR-014-cursor-agents-remove-hpa.md TODO.md
git commit -m "docs(adr-014): accept after production verification"
```

---

## Self-review (re-run after the PR #46 review)

1. **Spec coverage:**
   - §5.1–5.3 (interface, internals, callers): Task 1 (done in #46, `bb760da`).
   - §5.4 docs: module README in Task 1 Step 9; ADR-010 one-liner in Task 2 (done in #46, `df6fb54`); ADR-014 acceptance in Task 4 Step 6; `TODO.md` in Task 4 Step 6.
   - §5.5 tests (now including the `replicas` output and the pause case): Task 1 Steps 2–7.
   - §6 state impact: Task 3 Step 1, Task 4 Steps 1/4.
   - §6.3: Task 4 Steps 2/4.
   - §7 compatibility, zero-downtime tfvars order and merge order: Task 3 (Steps 2–6) and Global Constraints.
   - §8 verification: Task 1 Step 10 and Task 4.
   - Name-collision boundary: Global Constraints and Task 4 Steps 1/5.
   - Single-PR flow: design, plan, ADR-014 and implementation are all in #46; no step refers to a separate code PR or to docs already on `master`.
2. **Placeholders:** these are runtime values, each filled in at a named step: `<LIVE>`, `<a>/<b>`, `<env>` and `PROD_CTX` (Task 3 Step 1), and `YYYY-MM-DD` (Task 4 Step 6). The implementation PR is no longer a placeholder (#46). There are no TBDs and no copy-from-elsewhere steps.
3. **Consistency:** these names are identical across the design, plan and ADR-014: field `replicas`, output `replicas`, harness module `agents`, test file `tests/replicas.tftest.hcl`, 3 test runs, ADR-014 file name, `--context "$PROD_CTX"` / `--kubeconfig "$K3D_KUBECONFIG"`. The module diffs and tests were re-prototyped on TF 1.15.0 + kubernetes 2.38.0. They fail on master (0 passed, 1 failed, 2 skipped), pass after the change (3 passed), `replicas = 1.5` is rejected, and `terraform fmt -check` is clean.
