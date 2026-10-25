# Cursor agents `KUBE_CONFIG_PATH` Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Merge plaintext `KUBE_CONFIG_PATH=/workspace/kubeconfig` into Cursor agents `extra_env` in `examples/complete` so workers see the workspace kubeconfig path.

**Architecture:** Keep SOPS `cursor.extra_env` for secrets; in `main.tf` use `merge(..., { KUBE_CONFIG_PATH = "/workspace/kubeconfig" })` so the path is Git-visible and wins over a colliding SOPS key. Do not provision the file or change the module.

**Tech Stack:** Terraform (`examples/complete` wrapper), existing `extra_env` → Secret/`envFrom` path from ADR-010 / prior extra_env work.

**Spec:** [docs/superpowers/specs/2026-10-18-cursor-agents-kube-config-path-design.md](../specs/2026-10-18-cursor-agents-kube-config-path-design.md)

## Global Constraints

- Env var only — do not create, mount, or copy a kubeconfig file.
- `examples/complete` only — do not change `terraform/modules/cursor-self-hosted-agents/`.
- Exact path: `/workspace/kubeconfig`.
- Exact key: `KUBE_CONFIG_PATH` (do not set `KUBECONFIG`).
- Literal last in `merge()` so it overrides a SOPS collision.
- Run Terraform via `devbox run --` unless `DEVBOX_SHELL_ENABLED` is set.

## File map

| File | Responsibility |
| --- | --- |
| `examples/complete/main.tf` | Merge `KUBE_CONFIG_PATH` into `cursor_self_hosted_agents_config.extra_env` |
| `examples/complete/README.md` | Document the env var and that the file is not provisioned |

---

### Task 1: Merge path into extra_env + README

**Files:**
- Modify: `examples/complete/main.tf` (cursor_self_hosted_agents_config.extra_env)
- Modify: `examples/complete/README.md` (Secrets section)

**Interfaces:**
- Consumes: `local.secrets.cursor.extra_env` (existing map from SOPS)
- Produces: `extra_env` map that always includes `KUBE_CONFIG_PATH=/workspace/kubeconfig`

- [ ] **Step 1: Update `extra_env` in main.tf**

Replace:

```hcl
    extra_env                   = local.secrets.cursor.extra_env
```

with:

```hcl
    extra_env = merge(
      local.secrets.cursor.extra_env,
      { KUBE_CONFIG_PATH = "/workspace/kubeconfig" },
    )
```

Keep `extra_env_restart_on_change = true` and the rest of the config object unchanged.

- [ ] **Step 2: Document in README**

In the Secrets table (or immediately under it), add a note such as:

```markdown
| `cursor.extra_env` | Extra agent env (SOPS); `main.tf` also merges `KUBE_CONFIG_PATH=/workspace/kubeconfig` (file not provisioned) |
```

If `cursor.extra_env` is not already a table row, add that row; do not invent other keys.

- [ ] **Step 3: Format and validate**

```bash
devbox run -- terraform -chdir=examples/complete fmt
devbox run -- terraform -chdir=examples/complete init -backend=false -input=false
devbox run -- terraform -chdir=examples/complete validate
```

Expected: `Success! The configuration is valid.`

Confirm with a quick grep that the module directory was not modified:

```bash
git status -- terraform/modules/cursor-self-hosted-agents
```

Expected: clean (no changes).

- [ ] **Step 4: Commit**

```bash
git add examples/complete/main.tf examples/complete/README.md
git commit -m "$(cat <<'EOF'
feat(examples/complete): set cursor agents KUBE_CONFIG_PATH

Merge /workspace/kubeconfig into extra_env so My Machines workers point
Terraform/kubectl at the workspace kubeconfig path without storing it in SOPS.
EOF
)"
```

---

## Spec coverage (self-review)

| Spec requirement | Task |
| --- | --- |
| merge in main.tf with exact path | 1 |
| README note; file not provisioned | 1 |
| Module unchanged | 1 (grep check) |
| No `KUBECONFIG` | 1 |
| validate | 1 |
