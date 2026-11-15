# Shared `provision` Recipe Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Define `provision` once in `examples/justfile.common` and use it from both `examples/complete` and `examples/onepassword`, running the identical phased Argo CD / Pocket ID flow.

**Architecture:** A new shared justfile at `examples/` owns the k3d/env variables and the phased `provision` recipe, parameterized by `tf_dir`, `secrets_file`, `env`. Each example keeps a thin justfile that calls it via `just --justfile`. `examples/onepassword` mirrors `examples/complete`'s module inputs so the phases succeed, differing only in the secret source (1Password vs SOPS).

**Tech Stack:** Just, Terraform 1.15.0, k3d, kubectl, bash — all inside `devbox`.

**Spec:** `docs/superpowers/specs/2026-11-15-shared-provision-recipe-design.md` (see its **Revision 2026-11-15**).

## Global Constraints

- Run every command inside devbox: `devbox run -- <cmd>` or a `devbox shell`.
- Live k3d verification is required before "done" (AGENTS — Local Kubernetes testing).
- Do not commit secrets, OTP codes, or age keys.
- Only the owner-approved `examples/onepassword/variables.tf` additions
  (`argocd_root_app_enabled`, `pocketid_oidc_enabled`, `coder_enabled`) are allowed;
  no other new `examples/` variables.
- The k3d cluster name stays `homelab-sandbox` / `env("K3D_CLUSTER_NAME", …)`.
- `just provision` from the repo root must keep working.

## Review Focus

- The phased recipe passes `-var 'argocd_root_app_enabled=false' -var
  'pocketid_oidc_enabled=false' -var 'coder_enabled=false'`: every caller must
  declare those root variables or Terraform fails `Value for undeclared variable`.
- Running the shared recipe from `examples/onepassword` (no `k3d-env` there): the
  recipe must export `KUBECONFIG`/`KUBE_CONFIG_PATH` itself.
- A bare `terraform plan` on a greenfield `onepassword` fails on the missing
  `Application` CRD — only the phased flow (root app off first) works.
- `argocd_github_token` / `pocketid_api_token` are indexed by label: a missing
  1Password field fails plan with `Invalid index`.
- `examples/complete` plan output unchanged by the refactor (no `.tf` touched).

---

### Task 1: Add `examples/justfile.common` and rewire `examples/complete`

**Files:**
- Create: `examples/justfile.common`
- Modify: `examples/complete/justfile` (replace `provision`, drop `tf_chdir`)

**Interfaces:**
- Consumes: nothing.
- Produces: recipe `provision tf_dir secrets_file="" env=environment` (always
  phased) and variables `repo_root`, `kubeconfig`, `k3d`, `kubectl`,
  `environment` in `examples/justfile.common`.

- [ ] **Step 1: Create `examples/justfile.common`**

```just
# Shared provision recipe for examples/* (complete, onepassword).
# Paths are recipe arguments: an imported file cannot see the importer's
# variables, and source_directory() here is examples/ (the repo root is one up).

common_dir := source_directory()
repo_root := parent_directory(common_dir)
kubeconfig := env("K3D_KUBECONFIG", repo_root / "kubeconfig")
k3d := require("k3d")
kubectl := require("kubectl")

default_env_name := env("HOSTNAME")
devpod_workspace_id := if env("DEVPOD", "false") == "true" {
  env("DEVPOD_WORKSPACE_ID", default_env_name)
} else {
  default_env_name
}
environment := env("ENV", devpod_workspace_id)

# Provision one example's Terraform root against the local k3d cluster.
# Same phased flow for every example.
# tf_dir        terraform root, relative to the repo root
# secrets_file  age-encrypted secrets to require; "" selects the 1Password path
[group('k3d')]
provision tf_dir secrets_file="" env=environment:
    #!/usr/bin/env bash
    set -euo pipefail
    cd {{quote(repo_root)}}
    if [[ -n {{quote(secrets_file)}} ]]; then
      [[ -f {{quote(secrets_file)}} ]] || { echo "Missing {{secrets_file}} (age-encrypted secrets)" >&2; exit 1; }
    else
      if [[ -z "${OP_SERVICE_ACCOUNT_TOKEN:-}" ]]; then
        [[ -n "${OP_CONNECT_HOST:-}" && -n "${OP_CONNECT_TOKEN:-}" ]] || { echo "Set OP_SERVICE_ACCOUNT_TOKEN, or OP_CONNECT_HOST + OP_CONNECT_TOKEN" >&2; exit 1; }
      fi
    fi
    [[ -f {{quote(kubeconfig)}} ]] || { echo "Run just k3d-up first" >&2; exit 1; }
    export KUBECONFIG={{quote(kubeconfig)}}
    export KUBE_CONFIG_PATH={{quote(kubeconfig)}}

    terraform -chdir={{tf_dir}} init -input=false
```

- [ ] **Step 2: Move the phased bootstrap body**

Append `examples/complete/justfile:102-183` (pre-refactor) to the recipe body,
indented the same, immediately after the `init` line, substituting
`{{tf_chdir}}` → `{{tf_dir}}` and dropping the old `eval "$(just k3d-env)"`
line. Leave `{{env}}`, `{{kubectl}}`, `{{quote(repo_root)}}`, and the helpers
(`in_state`, `apply_all`, `wait_pocket_id_magicdns`, `pocket_id_healthy`)
unchanged.

- [ ] **Step 3: Replace `examples/complete/justfile`'s `provision`**

Add `common_jf := source_directory() / "../justfile.common"` near the top,
keep `tf_dir := "examples/complete"` (used by `destroy`), replace `provision` with:

```just
[group('k3d')]
provision env=(environment):
    just --justfile {{quote(common_jf)}} provision {{quote(tf_dir)}} {{quote(secrets_file)}} {{quote(env)}}
```

- [ ] **Step 4: Verify recipe wiring offline**

Run: `devbox run -- just --list | rg provision && devbox run -- just --summary | tr ' ' '\n' | rg -c '^provision$'`
Expected: `provision` listed; count `1`.

- [ ] **Step 5: Verify the missing-secrets failure path**

Run: `devbox run -- just --justfile examples/justfile.common provision examples/complete /tmp/does-not-exist.enc.yaml`
Expected: non-zero with `Missing /tmp/does-not-exist.enc.yaml (age-encrypted secrets)`, before `init`.

- [ ] **Step 6: Verify the moved body is byte-identical**

Run: `git show HEAD:examples/complete/justfile | sed -n '102,183p' | sed 's/{{tf_chdir}}/{{tf_dir}}/g' > /tmp/orig.txt` and compare against the moved block.
Expected: `diff` clean.

- [ ] **Step 7: Live k3d verify `examples/complete`**

`just k3d-up` → `eval "$(just k3d-env)"` → `just provision`.
Expected: phased bootstrap completes — Argo CD `/healthz`, `platform-pocket-id`
Healthy, Pocket ID MagicDNS `HTTP 200/302`, Argo apps Synced/Healthy.

- [ ] **Step 8: Commit**

```bash
git add examples/justfile.common examples/complete/justfile
git commit -m "refactor(examples): share the phased provision recipe via examples/justfile.common"
```

---

### Task 2: Make `examples/onepassword` run the same flow

**Files:**
- Create: `examples/onepassword/justfile`
- Modify: `examples/onepassword/variables.tf` (3 owner-approved variables)
- Modify: `examples/onepassword/main.tf` (mirror `complete`'s minimum inputs)
- Modify: `examples/onepassword/README.md`

**Interfaces:**
- Consumes: `provision tf_dir secrets_file="" env=environment` from Task 1.
- Produces: `examples/onepassword` able to run the phased flow; new 1Password field `argocd_github_token`.

- [ ] **Step 1: Create `examples/onepassword/justfile`**

```just
# examples/onepassword — 1Password-backed example; same flow as complete.
common_jf := source_directory() / "../justfile.common"

[group('k3d')]
provision *args:
    just --justfile {{quote(common_jf)}} provision "examples/onepassword" "" {{args}}
```

- [ ] **Step 2: Add the three variables to `examples/onepassword/variables.tf`**

`argocd_root_app_enabled` (bool, default `true`), `pocketid_oidc_enabled`
(bool, default `true`), `coder_enabled` (bool, default `false`).

- [ ] **Step 3: Mirror `complete`'s inputs in `examples/onepassword/main.tf`**

Add/extend the `module "k8s"` block: `tailscale_operator_enabled = true`,
`argocd_enabled = true`, `argocd_ui_enabled = true`,
`argocd_features_profile = "k3d"`,
`argocd_github_token = local.op_fields["argocd_github_token"]`,
`argocd_root_app_enabled = var.argocd_root_app_enabled`,
`pocketid_oidc_enabled = var.pocketid_oidc_enabled`,
`coder_enabled = var.coder_enabled`, `pocketid_api_token = local.op_fields["pocketid_api_token"]`.

- [ ] **Step 4: Verify offline**

Run: `devbox run -- terraform -chdir=examples/onepassword fmt -check && devbox run -- terraform -chdir=examples/onepassword validate`
Expected: valid (pre-existing helm-provider warnings allowed); no undeclared-variable error.

- [ ] **Step 5: Verify the OP-token preflight**

Run: `env -u OP_SERVICE_ACCOUNT_TOKEN -u OP_CONNECT_HOST -u OP_CONNECT_TOKEN devbox run -- just --justfile examples/onepassword/justfile provision`
Expected: non-zero with `Set OP_SERVICE_ACCOUNT_TOKEN, …`, before `init`.

- [ ] **Step 6: Live k3d verify `examples/onepassword` (after the owner adds the `argocd_github_token` field)**

On the `onepassword-example` cluster: `just --justfile examples/onepassword/justfile provision`.
Expected: phased bootstrap completes (Argo CD `/healthz`, `platform-pocket-id`
Healthy, MagicDNS). If `platform-pocket-id` never goes Healthy, record the sops
operator gap from the spec's Revision section.

- [ ] **Step 7: Commit**

```bash
git add examples/onepassword/justfile examples/onepassword/variables.tf examples/onepassword/main.tf examples/onepassword/README.md
git commit -m "feat(examples): run onepassword through the shared phased provision flow"
```
