# Cursor agents `extra_env` Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add an additive `config.extra_env` map that injects secrets into Cursor My Machines workers via a dedicated Kubernetes Secret and `envFrom`, with optional pod-hash restarts (`extra_env_restart_on_change`, default true).

**Architecture:** Keep required `cursor_api_key` / `github_pat` / `github_username`. When the deploy gate passes and `extra_env` is non-empty, create Secret `cursor-extra-env` and attach `envFrom.secretRef` on the worker container. When `extra_env_restart_on_change` is true and the map is non-empty, set pod-template annotation `cursor.homelab/extra-env-hash = sha256(jsonencode(extra_env))` so map edits roll the StatefulSet.

**Tech Stack:** Terraform ≥ 1.15 (pinned in `devbox.json`), hashicorp/kubernetes provider, existing nested module under `terraform/modules/cursor-self-hosted-agents`.

**Spec:** [docs/superpowers/specs/2026-10-18-cursor-agents-extra-env-design.md](../specs/2026-10-18-cursor-agents-extra-env-design.md)

## Global Constraints

- Additive only — do not remove or rename `cursor_api_key`, `github_pat`, `github_username`.
- Secret name: `cursor-extra-env`; annotation key: `cursor.homelab/extra-env-hash`.
- No Terraform validation on colliding env names (document last-wins).
- Do not migrate built-in `CURSOR_API_KEY` / `GIT_PAT` to `secretKeyRef` in this plan.
- Always run Terraform via `devbox run --` unless already inside a `devbox shell` (`DEVBOX_SHELL_ENABLED` set).
- Wire optional fields through `terraform/`, `examples/disaster-recovery/`, and keep `examples/complete/` type-compatible (defaults mean no call-site change required).

## File map

| File | Responsibility |
| --- | --- |
| `terraform/modules/cursor-self-hosted-agents/variables.tf` | Add `extra_env` + `extra_env_restart_on_change` on `config` |
| `terraform/modules/cursor-self-hosted-agents/main.tf` | Locals, Secret, `dynamic env_from`, annotation |
| `terraform/modules/cursor-self-hosted-agents/README.md` | Document fields, Secret, restart, collisions, sensitivity |
| `terraform/variables.tf` | Mirror optional fields on root `cursor_self_hosted_agents_config` |
| `terraform/cursor-self-hosted-agents.tf` | Pass new fields into the module config object |
| `examples/disaster-recovery/variables.tf` | Mirror object type (DR stays disabled by default) |
| `docs/decisions/ADR-010-cursor-my-machines-dind.md` | One-line Consequences note (optional but included) |

`examples/complete/main.tf` needs no change if root optionals default correctly (object literal omits new keys → defaults apply).

---

### Task 1: Module config fields + Secret + envFrom + restart hash

**Files:**
- Modify: `terraform/modules/cursor-self-hosted-agents/variables.tf`
- Modify: `terraform/modules/cursor-self-hosted-agents/main.tf`
- Modify: `terraform/modules/cursor-self-hosted-agents/README.md`

**Interfaces:**
- Consumes: existing `var.config`, `local.deploy`, `kubernetes_namespace_v1.cursor_agents`
- Produces: `var.config.extra_env` (`map(string)`, default `{}`); `var.config.extra_env_restart_on_change` (`bool`, default `true`); Secret `cursor-extra-env` when deploy && map non-empty; annotation when restart-on-change && map non-empty

- [ ] **Step 1: Extend the module `config` object type**

In `terraform/modules/cursor-self-hosted-agents/variables.tf`, inside the `type = object({...})` for `variable "config"`, add after `namespace`:

```hcl
    extra_env                   = optional(map(string), {})
    extra_env_restart_on_change = optional(bool, true)
```

Do not add these keys to the `default = { ... }` block (optional defaults apply when omitted). Update the variable `description` to mention extra env secrets.

- [ ] **Step 2: Add locals for extra-env gating and hash**

Near the top of `terraform/modules/cursor-self-hosted-agents/main.tf` `locals` block, add:

```hcl
  extra_env_enabled = local.deploy && length(var.config.extra_env) > 0
  extra_env_hash    = local.extra_env_enabled && var.config.extra_env_restart_on_change ? sha256(jsonencode(var.config.extra_env)) : null
```

- [ ] **Step 3: Create the extra-env Secret**

After `kubernetes_secret_v1.cursor_credentials`, add:

```hcl
resource "kubernetes_secret_v1" "cursor_extra_env" {
  count = local.extra_env_enabled ? 1 : 0

  metadata {
    name      = "cursor-extra-env"
    namespace = kubernetes_namespace_v1.cursor_agents[0].metadata[0].name
  }

  data = var.config.extra_env
}
```

- [ ] **Step 4: Attach `envFrom` and optional hash annotation on the StatefulSet**

Inside `kubernetes_stateful_set_v1.cursor_agent` → `spec.template.metadata`, change labels-only metadata to include annotations when hashed:

```hcl
      metadata {
        labels = {
          app = local.sts_name
        }

        annotations = local.extra_env_hash != null ? {
          "cursor.homelab/extra-env-hash" = local.extra_env_hash
        } : null
      }
```

Inside the `cursor-agent` container, after the existing `env` blocks (and before `port`), add:

```hcl
          dynamic "env_from" {
            for_each = local.extra_env_enabled ? [1] : []
            content {
              secret_ref {
                name = kubernetes_secret_v1.cursor_extra_env[0].metadata[0].name
              }
            }
          }
```

- [ ] **Step 5: Update module README**

In `terraform/modules/cursor-self-hosted-agents/README.md`:

1. Add to the `config` object table:

| Field | Description | Default |
| --- | --- | --- |
| `extra_env` | Map of extra secret env vars injected via Secret `cursor-extra-env` + `envFrom` | `{}` |
| `extra_env_restart_on_change` | When true and `extra_env` non-empty, set pod annotation `cursor.homelab/extra-env-hash` so map edits roll the StatefulSet | `true` |

2. Add a short **Extra env** section stating:
   - Secret name `cursor-extra-env`; empty map → no Secret / no `envFrom`
   - Nesting secrets in `config` makes the whole object sensitive in plans/state
   - Do not override `CURSOR_API_KEY`, `GIT_PAT`, `HOME`, `WORKER_DIR` (last-wins; no TF guard)
   - `extra_env_restart_on_change = false` updates the Secret in place without rolling pods

- [ ] **Step 6: Format and validate the module path**

```bash
devbox run -- terraform -chdir=terraform/modules/cursor-self-hosted-agents fmt
devbox run -- terraform -chdir=terraform init -backend=false -input=false
devbox run -- terraform -chdir=terraform validate
```

Expected: `Success! The configuration is valid.` (module is exercised via root `terraform/` which references it).

- [ ] **Step 7: Commit**

```bash
git add terraform/modules/cursor-self-hosted-agents/variables.tf \
  terraform/modules/cursor-self-hosted-agents/main.tf \
  terraform/modules/cursor-self-hosted-agents/README.md
git commit -m "$(cat <<'EOF'
feat(cursor-agents): inject extra_env via Secret and envFrom

Add config.extra_env and optional restart-on-change hash so operators can
pass additional secrets into My Machines workers without touching the
required Cursor/GitHub auth inputs.
EOF
)"
```

---

### Task 2: Root module type + pass-through

**Files:**
- Modify: `terraform/variables.tf` (object type for `cursor_self_hosted_agents_config`)
- Modify: `terraform/cursor-self-hosted-agents.tf` (config object literal passed to module)

**Interfaces:**
- Consumes: Task 1 module fields
- Produces: Root `cursor_self_hosted_agents_config.extra_env` / `.extra_env_restart_on_change` available to callers

- [ ] **Step 1: Extend root variable object type**

In `terraform/variables.tf` on `variable "cursor_self_hosted_agents_config"`, add the same two optional attributes after `namespace`:

```hcl
    extra_env                   = optional(map(string), {})
    extra_env_restart_on_change = optional(bool, true)
```

Update the variable description to mention extra env.

- [ ] **Step 2: Pass fields into the nested module**

In `terraform/cursor-self-hosted-agents.tf`, extend the `config = { ... }` block:

```hcl
    namespace                    = var.cursor_self_hosted_agents_config.namespace
    extra_env                   = var.cursor_self_hosted_agents_config.extra_env
    extra_env_restart_on_change = var.cursor_self_hosted_agents_config.extra_env_restart_on_change
```

- [ ] **Step 3: Format and validate**

```bash
devbox run -- terraform -chdir=terraform fmt
devbox run -- terraform -chdir=terraform validate
```

Expected: valid configuration.

- [ ] **Step 4: Commit**

```bash
git add terraform/variables.tf terraform/cursor-self-hosted-agents.tf
git commit -m "$(cat <<'EOF'
feat(terraform): wire cursor agents extra_env through root config

Expose extra_env and extra_env_restart_on_change on the root knobs object
and pass them into the nested cursor-self-hosted-agents module.
EOF
)"
```

---

### Task 3: examples/disaster-recovery type mirror

**Files:**
- Modify: `examples/disaster-recovery/variables.tf` (`cursor_self_hosted_agents_config` object type only)

**Interfaces:**
- Consumes: Task 2 root type shape
- Produces: DR wrapper accepts the same optional fields (defaults keep workers off)

- [ ] **Step 1: Mirror optional fields on DR variable**

In `examples/disaster-recovery/variables.tf`, add to `cursor_self_hosted_agents_config` object type after `namespace`:

```hcl
    extra_env                   = optional(map(string), {})
    extra_env_restart_on_change = optional(bool, true)
```

`examples/disaster-recovery/main.tf` already passes `cursor_self_hosted_agents_config = var.cursor_self_hosted_agents_config` — no change needed there.

- [ ] **Step 2: Format and validate DR root**

```bash
devbox run -- terraform -chdir=examples/disaster-recovery fmt
devbox run -- terraform -chdir=examples/disaster-recovery init -backend=false -input=false
devbox run -- terraform -chdir=examples/disaster-recovery validate
```

Expected: valid (or init/validate succeeds without type errors). If `PG_CONN_STR` is required for init, use `-backend=false` as above.

- [ ] **Step 3: Commit**

```bash
git add examples/disaster-recovery/variables.tf
git commit -m "$(cat <<'EOF'
feat(examples/disaster-recovery): accept cursor agents extra_env on config object

Keep the DR wrapper type in sync with the root module so optional
extra_env fields do not break variable assignment.
EOF
)"
```

---

### Task 4: ADR note + acceptance cross-check

**Files:**
- Modify: `docs/decisions/ADR-010-cursor-my-machines-dind.md` (Consequences — short amend)
- Verify: `examples/complete/main.tf` still type-checks against root (no edit required)

**Interfaces:**
- Consumes: Tasks 1–3 complete
- Produces: Documented operator-facing behavior in ADR

- [ ] **Step 1: Amend ADR-010 Consequences**

Add one bullet under Consequences (or Decision follow-up):

```markdown
- **Extra env (2026-10-18):** `config.extra_env` injects additional secrets via
  Secret `cursor-extra-env` + container `envFrom`. Default
  `extra_env_restart_on_change = true` hashes the map onto the pod template
  (`cursor.homelab/extra-env-hash`) so edits roll workers; set false to update
  the Secret without a rollout.
```

- [ ] **Step 2: Validate examples/complete still configures**

```bash
devbox run -- terraform -chdir=examples/complete init -backend=false -input=false
devbox run -- terraform -chdir=examples/complete validate
```

Expected: valid. `examples/complete/main.tf` omits `extra_env` → defaults `{}` / `true`.

- [ ] **Step 3: Manual acceptance checklist (plan-time)**

If a kubecontext and decryptable secrets are available, optional live check:

```bash
# After apply with extra_env = { "FOO" = "bar" }:
kubectl get secret cursor-extra-env -n cursor-agents -o jsonpath='{.data}' | head
kubectl get pod -n cursor-agents -o yaml | grep -A2 'envFrom\|extra-env-hash'
```

Without a cluster, treat Task 1–3 validate + README/ADR as done; live FOO check is optional.

- [ ] **Step 4: Commit**

```bash
git add docs/decisions/ADR-010-cursor-my-machines-dind.md
git commit -m "$(cat <<'EOF'
docs(ADR-010): note cursor agents extra_env and restart-on-change

Record the additive Secret/envFrom path and the default pod-hash
restart knob for My Machines workers.
EOF
)"
```

---

## Spec coverage (self-review)

| Spec requirement | Task |
| --- | --- |
| Additive map on `config.extra_env` | 1, 2 |
| Separate Secret `cursor-extra-env` + `envFrom` | 1 |
| Empty map → no Secret / no `envFrom` | 1 (`local.extra_env_enabled`) |
| `extra_env_restart_on_change` default true + hash annotation | 1 |
| No collision validation | 1 (docs only) |
| Root + DR + examples type compatibility | 2, 3, 4 |
| Module README | 1 |
| Built-in secretKeyRef migration out of scope | — (not in any task) |
| Acceptance criteria 1–5 | 1–4 (+ optional live check in 4) |
