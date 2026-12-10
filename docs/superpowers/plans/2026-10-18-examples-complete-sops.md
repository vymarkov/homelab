# examples/complete SOPS provider Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Move `terraform-dev/` to `examples/complete/`, load secrets via `carlpett/sops` + `secrets.enc.yaml`, and colocate k3d/provision just recipes with a root `import`.

**Architecture:** Thin example root calls `module.k8s` from `../../terraform`. Non-secrets are literals or slim override variables in `main.tf` / `variables.tf`. Sensitive values come from `data.sops_file`. Local backend and state move with the directory. Just recipes live in `examples/complete/justfile`; root `justfile` imports them.

**Tech Stack:** Terraform 1.15, carlpett/sops, SOPS + age, Just ≥1.40 (`import`), k3d.

**Spec:** `docs/superpowers/specs/2026-10-18-examples-complete-sops-design.md`

## Global Constraints

- Do not change `terraform/`, `examples/disaster-recovery/`, or `decrypt_secrets.sh` for production/DR.
- Do not commit plaintext secrets, `.tfvars`, or `*.tfstate`.
- Age recipient: lab key already in `.sops.yaml`.
- Module source after move: `../../terraform`.
- Root justfile uses `import` (not `mod`) so recipe names stay flat.
- Work on a feature branch (not commit directly to master unless user already approved).

---

### Task 1: Move `terraform-dev` → `examples/complete` and fix module source

**Files:**
- Move: `terraform-dev/` → `examples/complete/` (tracked + local state)
- Modify: `examples/complete/main.tf` (source path)
- Delete after later tasks: step tfvars, `terraform.tfvars.example`

**Interfaces:**
- Produces: `examples/complete/` root with `source = "../../terraform"`

- [ ] **Step 1: Create branch**

```bash
git checkout -b feat/examples-complete-sops
```

- [ ] **Step 2: Move directory (tracked + local state)**

```bash
mkdir -p examples
git mv terraform-dev examples/complete
# Preserve local state/backups if present (gitignored):
# already moved if whole tree was renamed; if not:
# mv any leftover terraform-dev/*state* into examples/complete/
```

- [ ] **Step 3: Fix module source**

In `examples/complete/main.tf`, change `source = "../terraform"` to `source = "../../terraform"`.

- [ ] **Step 4: Commit**

```bash
git add -A examples/complete
git commit -m "refactor: move terraform-dev to examples/complete"
```

---

### Task 2: Add `providers.tf`, slim variables, wire SOPS secrets

**Files:**
- Create: `examples/complete/providers.tf`
- Create: `examples/complete/secrets.yaml` (plaintext temp) → encrypt to `secrets.enc.yaml`
- Modify: `examples/complete/main.tf`, `examples/complete/variables.tf`
- Modify: `.sops.yaml`
- Delete: `examples/complete/step1.tfvars`, `step2.tfvars`, `step3.tfvars`, `terraform.tfvars.example`

**Interfaces:**
- Consumes: lab age key via `SOPS_AGE_KEY` or keys.txt
- Produces: `data.sops_file.secrets`; module args from YAML + literals

**Secrets YAML keys (string values):**

```yaml
cloudflare_api_token: "dev0000000000000000000000000000000000000"
tailscale_oauth_client_id: "dev-unused"
tailscale_oauth_client_secret: "dev-unused"
postgresql_backup_s3_access_key: "dev-unused-access-key"
postgresql_backup_s3_secret_key: "dev-unused-secret-key"
argocd_backup_s3_access_key: "dev-unused-access-key"
argocd_backup_s3_secret_key: "dev-unused-secret-key"
argocd_backup_encryption_key: ""
argocd_github_token: ""
sops_age_private_key: ""
pocketid_api_token: "00000000-0000-0000-0000-000000000000"
coderd_api_token: ""
coder_github_app_client_id: ""
coder_github_app_client_secret: ""
cursor_self_hosted_agents_api_key: ""
cursor_self_hosted_agents_github_pat: ""
cursor_self_hosted_agents_github_username: ""
```

Operators replace real values with `sops examples/complete/secrets.enc.yaml`.

**`providers.tf`:**

```hcl
terraform {
  required_providers {
    sops = {
      source  = "carlpett/sops"
      version = "~> 1.0"
    }
  }
}

provider "sops" {}
```

(Child module still brings its own providers; root only needs to declare sops for the data source.)

**Slim `variables.tf`:** keep only override knobs used by just/`-var`:

- `env` (default `"sandbox"`)
- `argocd_root_app_enabled` (default `false`)
- `tailscale_dnsconfig_enabled` (default `false`) — if provision/docs need it
- `pocketid_oidc_enabled` (default `false`)
- `coder_enabled` (default `false`)
- `coder_template_enabled` (default `false`)
- `coder_external_auth_enabled` (default `false`)

**`main.tf`:** `data "sops_file" "secrets" { source_file = "${path.module}/secrets.enc.yaml" }`; hardcode non-secret module args (step-1-safe defaults); pass secrets from `data.sops_file.secrets.data["…"]`; pass override vars for the slim set.

- [ ] **Step 1: Add `.sops.yaml` rule**

```yaml
  - path_regex: examples/complete/secrets\.enc\.yaml$
    age: age1szps3qnv5uvgfnlcyrkj78gvrtkyfdu4qhejnpnaq03mzeulqpwsgk05rd
```

- [ ] **Step 2: Write plaintext secrets.yaml, encrypt, delete plaintext**

```bash
# write secrets.yaml with dummy values above
devbox run -- sops encrypt --filename-override examples/complete/secrets.enc.yaml secrets.yaml > examples/complete/secrets.enc.yaml
# or: sops -e secrets.yaml > examples/complete/secrets.enc.yaml after path_regex matches
rm secrets.yaml
```

- [ ] **Step 3: Write providers.tf, rewrite main.tf + variables.tf, delete step/example tfvars**

- [ ] **Step 4: Init + validate**

```bash
devbox run -- terraform -chdir=examples/complete init
devbox run -- terraform -chdir=examples/complete fmt
devbox run -- terraform -chdir=examples/complete validate
```

Expected: init downloads sops provider; validate OK (plan may need kubeconfig).

- [ ] **Step 5: Commit**

```bash
git add examples/complete .sops.yaml
git commit -m "feat(examples/complete): load secrets via carlpett/sops"
```

---

### Task 3: Move k3d just recipes + root import

**Files:**
- Create: `examples/complete/justfile`
- Modify: root `justfile` (strip k3d recipes; `import 'examples/complete/justfile'`)

**Interfaces:**
- Root defines `kubeconfig`, tool `require`s, `environment` (visible after import)
- Example justfile uses those vars; `repo_root` / `tf_chdir` pinned so paths work when `justfile_directory()` is the example dir

**Example justfile pattern:**

```just
# When imported, variables from the root justfile are in scope.
# Prefer root-defined kubeconfig; terraform root is this directory.
tf_root := justfile_directory()
repo_root := justfile_directory() / "../.."

# recipes k3d-up … destroy, with:
#   cd {{quote(repo_root)}}
#   terraform -chdir=examples/complete …
#   [[ -f examples/complete/secrets.enc.yaml ]]
```

Because Just `import` merges into the importer, `justfile_directory()` in imported recipes typically resolves to the **importing** (root) justfile directory on Just 1.40+. Verify with a quick `just k3d-env` / echo; if it resolves to `examples/complete`, use `repo_root` as above. Adjust once after first run.

- [ ] **Step 1: Write `examples/complete/justfile` with moved recipes (paths updated)**

- [ ] **Step 2: Slim root `justfile` to helpers + `import 'examples/complete/justfile'`**

- [ ] **Step 3: Verify listing**

```bash
just --list
# expect k3d-up, provision, destroy present
```

- [ ] **Step 4: Commit**

```bash
git add justfile examples/complete/justfile
git commit -m "refactor(just): move k3d recipes into examples/complete"
```

---

### Task 4: Docs, gitignore, agent guidance

**Files:**
- Create: `examples/complete/README.md` (content from `docs/terraform-dev-bootstrap.md`, rewritten for SOPS + `-var` + new paths)
- Delete: `docs/terraform-dev-bootstrap.md`
- Modify: `.gitignore` (drop `!terraform-dev/step*.tfvars`)
- Modify path refs in: `AGENTS.md`, `CLAUDE.md`, `README.md`, `docs/k3d-dev-cluster.md`, `docs/argocd-cli-login.md`, `docs/pocket-id-account.md`, `.github/copilot-instructions.md`, and ADRs that mention terraform-dev as the live path (`ADR-002`, `ADR-010`, `ADR-012` lightly)
- Skip: `.superpowers/sdd/*` historical reports (optional one-line leave as-is)

- [ ] **Step 1: Write README + delete old bootstrap doc; retarget links**

- [ ] **Step 2: Update AGENTS/CLAUDE/README/k3d/copilot + .gitignore**

- [ ] **Step 3: Grep for leftover live guidance**

```bash
rg -n 'terraform-dev' --glob '!**/.superpowers/sdd/**' --glob '!docs/superpowers/**'
```

Expected: only historical ADR narrative or intentional “was terraform-dev” notes.

- [ ] **Step 4: Commit**

```bash
git commit -m "docs: retarget k3d bootstrap to examples/complete"
```

---

### Task 5: Verification

- [ ] **Step 1: fmt + validate + init**

```bash
devbox run -- terraform -chdir=examples/complete fmt -check
devbox run -- terraform -chdir=examples/complete init -input=false
devbox run -- terraform -chdir=examples/complete validate
```

- [ ] **Step 2: Optional plan if kubeconfig present**

```bash
eval "$(just k3d-env)"  # if cluster up
devbox run -- terraform -chdir=examples/complete plan -var='argocd_root_app_enabled=false'
```

- [ ] **Step 3: Confirm `just --list` and secrets decrypt**

```bash
devbox run -- sops decrypt examples/complete/secrets.enc.yaml >/dev/null
```

---

## Spec coverage checklist

| Spec item | Task |
| --- | --- |
| Move to examples/complete + state | 1 |
| Module source `../../terraform` | 1 |
| providers.tf + carlpett/sops | 2 |
| secrets.enc.yaml + .sops.yaml | 2 |
| No tfvars; non-secrets in main.tf | 2 |
| Drop step files | 2 |
| Slim variables for -var | 2 |
| justfile in example + root import | 3 |
| README from bootstrap doc | 4 |
| Doc/agent path updates | 4 |
| Success criteria verify | 5 |
