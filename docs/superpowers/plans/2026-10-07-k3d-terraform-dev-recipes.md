# k3d terraform-dev provision and destroy recipes

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add `just provision` and `just destroy` so `terraform-dev/` is applied onto an existing local k3d cluster and torn down without destroying Argo CD before the Pocket ID clients.

**Architecture:** The caller creates the cluster with `just k3d-up`. `provision` does not call `k3d-up`. It loads `k3d-env`, applies step 1, applies step 2, logs in with the Argo CD CLI, and waits until Application `platform-pocket-id` is Healthy. Only then does it apply step 3, which calls the Pocket ID API. `destroy` first applies with `pocketid_oidc_enabled=false` so those clients are deleted while Pocket ID is still up, then runs `terraform destroy`, then `just k3d-down`.

**Tech Stack:** just 1.40+, devbox `terraform@1.15.0`, `k3d@5.9.0`, `argocd@3.1.9`, `kubectl@1.33.3`.

## Global Constraints

- Recipes live in `justfile`, group `k3d`, next to `k3d-up` / `k3d-down`.
- `provision` does not call `k3d-up` and does not create the cluster. It fails if the kubeconfig from `k3d-up` is missing.
- Both recipes `cd` to the justfile directory before Terraform, so they work from any cwd.
- Terraform root is only `terraform-dev/`. Never `terraform/` or `terraform-dr/`.
- Var files, in order: `step1.tfvars`, then `step1.tfvars` + `step2.tfvars`, then all three. `terraform.tfvars` is auto-loaded and must already exist. Do not commit it.
- Wait for one Application: `platform-pocket-id`. No other app names in the wait.
- Argo CD login uses `--grpc-web`, `--insecure`, `--username admin`, and the Terraform output `argocd_admin_password`. `--insecure` skips the certificate prompt so the recipe does not hang; it still uses TLS. Do not use `--plaintext`. Do not print the password.
- `argocd app wait platform-pocket-id --health --timeout 900`.
- Destroy applies `-var=pocketid_oidc_enabled=false` before `terraform destroy`, with the same three `-var-file`s, then calls `just k3d-down`.
- Do not add top-level `require("terraform")` or `require("argocd")`. Those would make `just k3d-status` fail when the binaries are absent. The new recipes assume a devbox shell, same as the rest of this repo.
- This repo has no unit-test runner. Checks are `terraform validate`, `just --show`, and `rg`.

---

### Task 1: Export the Argo CD URL from terraform-dev

**Files:**

- Modify: `terraform-dev/outputs.tf`

**Interfaces:**

- Consumes: `module.k8s.argocd_url` from `terraform/argocd.tf` (`output "argocd_url"`)
- Produces: root output `argocd_url`, read with `terraform -chdir=terraform-dev output -raw argocd_url`

- [ ] **Step 1: Confirm the root does not export the URL**

```bash
rg -n 'output "argocd_url"' terraform-dev/outputs.tf
```

Expected: exit code `1` and no output. `terraform/argocd.tf` already has the module output.

- [ ] **Step 2: Add the output**

Append to `terraform-dev/outputs.tf`:

```hcl
output "argocd_url" {
  description = "Argo CD UI URL"
  value       = module.k8s.argocd_url
}
```

- [ ] **Step 3: Validate**

```bash
devbox run -- terraform -chdir=terraform-dev fmt
devbox run -- terraform -chdir=terraform-dev init -backend=false
devbox run -- terraform -chdir=terraform-dev validate
```

Expected: `Success! The configuration is valid.`

- [ ] **Step 4: Commit**

```bash
git add terraform-dev/outputs.tf
git commit -m "$(cat <<'EOF'
feat(terraform-dev): export the Argo CD URL

EOF
)"
```

---

### Task 2: Add provision and destroy recipes

**Files:**

- Modify: `justfile` (append after `k3d-env`)

**Interfaces:**

- Consumes: `argocd_url` and `argocd_admin_password` from Task 1; recipes `k3d-env` and `k3d-down`. Does not call `k3d-up`.
- Produces: `just provision` and `just destroy`

- [ ] **Step 1: Confirm the recipe names are absent**

```bash
rg -n '^provision:|^destroy:' justfile
```

Expected: exit code `1`.

- [ ] **Step 2: Append the recipes**

Append this to `justfile` after `k3d-env`:

```just
# Apply terraform-dev through step 2, wait until platform-pocket-id is Healthy,
# then apply step 3 (Pocket ID OIDC clients). Requires just k3d-up first.
[group('k3d')]
provision:
    #!/usr/bin/env bash
    set -euo pipefail
    cd {{quote(justfile_directory())}}
    [[ -f terraform-dev/terraform.tfvars ]] || { echo "Missing terraform-dev/terraform.tfvars" >&2; exit 1; }
    [[ -f {{quote(kubeconfig)}} ]] || { echo "Run just k3d-up first" >&2; exit 1; }
    eval "$(just k3d-env)"
    terraform -chdir=terraform-dev init -input=false
    terraform -chdir=terraform-dev apply -auto-approve -var-file=step1.tfvars
    terraform -chdir=terraform-dev apply -auto-approve \
      -var-file=step1.tfvars -var-file=step2.tfvars
    pass="$(terraform -chdir=terraform-dev output -raw argocd_admin_password)"
    url="$(terraform -chdir=terraform-dev output -raw argocd_url)"
    host="${url#https://}"
    argocd login "$host" --grpc-web --insecure --username admin --password "$pass"
    echo "Waiting for platform-pocket-id"
    found=0
    for _ in $(seq 1 60); do
      if argocd app get platform-pocket-id >/dev/null 2>&1; then
        found=1
        break
      fi
      sleep 10
    done
    [[ "$found" == "1" ]] || { echo "platform-pocket-id was not created" >&2; exit 1; }
    argocd app wait platform-pocket-id --health --timeout 900
    terraform -chdir=terraform-dev apply -auto-approve \
      -var-file=step1.tfvars -var-file=step2.tfvars -var-file=step3.tfvars

# Delete Pocket ID clients while the API is up, destroy terraform-dev, then delete k3d.
[group('k3d')]
destroy:
    #!/usr/bin/env bash
    set -euo pipefail
    cd {{quote(justfile_directory())}}
    [[ -f terraform-dev/terraform.tfvars ]] || { echo "Missing terraform-dev/terraform.tfvars" >&2; exit 1; }
    eval "$(just k3d-env)"
    terraform -chdir=terraform-dev init -input=false
    terraform -chdir=terraform-dev apply -auto-approve \
      -var-file=step1.tfvars -var-file=step2.tfvars -var-file=step3.tfvars \
      -var=pocketid_oidc_enabled=false
    terraform -chdir=terraform-dev destroy -auto-approve \
      -var-file=step1.tfvars -var-file=step2.tfvars -var-file=step3.tfvars \
      -var=pocketid_oidc_enabled=false
    just k3d-down
```

- [ ] **Step 3: Show the recipes**

```bash
just --show provision
just --show destroy
```

Expected: both commands exit `0`. `provision` contains `argocd app wait platform-pocket-id --health --timeout 900` and does not contain `platform-coder` or `app-atuin`. It may mention `k3d-up` in the "run this first" error. It must not run `just k3d-up`. `destroy` contains `-var=pocketid_oidc_enabled=false` twice and ends with `just k3d-down`.

```bash
rg -n '^[[:space:]]*just k3d-up$|platform-coder|app-atuin|platform-cnpg' justfile
```

Expected: exit code `1`. The error text `Run just k3d-up first` does not match. A line that executes `just k3d-up` does.

- [ ] **Step 4: Commit**

```bash
git add justfile
git commit -m "$(cat <<'EOF'
feat(k3d): add provision and destroy recipes for terraform-dev

EOF
)"
```

---

### Task 3: Document the recipes and the destroy order

**Files:**

- Modify: `docs/k3d-dev-cluster.md` (Commands section, and the tear-down sentence in Order of operations)

**Interfaces:**

- Consumes: recipe names from Task 2
- Produces: the doc lists `just provision` and `just destroy` and states that destroy turns `pocketid_oidc_enabled` off before `terraform destroy`

- [ ] **Step 1: Update the tear-down sentence**

In `docs/k3d-dev-cluster.md`, replace:

```markdown
5. **Tear down in reverse:** `terraform -chdir=terraform-dev destroy`, then
   `just k3d-down`.
```

with:

```markdown
5. **Tear down in reverse:** `just destroy`. That applies
   `pocketid_oidc_enabled=false` first so Pocket ID clients are deleted
   while the IdP is still up, then `terraform destroy`, then `just k3d-down`.
```

- [ ] **Step 2: Update the command list**

Replace the Commands section (from `## Commands` through the closing fence of its bash block) with:

````markdown
## Commands

```bash
just k3d-up
just provision
just k3d-status
just k3d-env
just destroy
just k3d-down
```

`just k3d-up` creates the cluster. `just provision` does not. It applies
`terraform-dev` step 1, step 2, waits until `platform-pocket-id` is Healthy,
then applies step 3. `terraform-dev/terraform.tfvars` must already exist.
````

- [ ] **Step 3: Confirm the names are documented**

```bash
rg -n 'just provision|just destroy|pocketid_oidc_enabled=false' docs/k3d-dev-cluster.md
```

Expected: exit code `0`, with all three strings present.

- [ ] **Step 4: Commit**

```bash
git add docs/k3d-dev-cluster.md
git commit -m "$(cat <<'EOF'
docs: describe k3d provision and destroy recipes

EOF
)"
```
