# AGENTS.md Improvement Spec

Audit of existing agent guidance (AGENTS.md created in this session) and the
Cursor rule file (`terraform/.cursor/rules/terraform-k8s.mdc`).

---

## What's good

### terraform-k8s.mdc
- Covers the three most common Terraform anti-patterns for this stack (namespace
  creation, PVC scheduling, enable/disable variables) with concrete bad/good
  examples.
- Namespace-in-locals rule prevents drift across multi-resource files.
- Exception list for the namespace rule is accurate and useful.
- Code examples are copy-paste ready.

### Repository structure
- `.gitignore` correctly excludes `*.tfvars` while allowing `*.enc.tfvars`.
- `devbox.json` pins all tool versions — reproducible across machines and CI.
- SOPS + age pattern is well-documented in README.
- `NOTES.md` captures operational gotchas (Neon SNI quirk, CNPG user limitation).
- `.env.example` documents every required env var with inline explanation.

---

## What's missing

### 1. No AGENTS.md (fixed in this session)
There was no top-level agent guidance file. Agents had no entry point for
understanding the repo layout, toolchain, or conventions.

### 2. No rule file for ArgoCD manifests
`argocd/` contains application manifests but there is no rule file describing
the expected structure, sync policy, or naming conventions for ArgoCD
`Application` CRDs.

### 3. No rule file for hetzner-k3s cluster config
`hetzner/hetzner-cluster.yaml` has no accompanying guidance on how to modify
it, what fields are sensitive, or how cluster reprovisioning interacts with
Terraform state.

### 4. Terraform rule file has no guidance on provider aliasing
The AWS provider is used for S3 validation but is configured with Longhorn
credentials. If PostgreSQL S3 credentials diverge, a second provider alias is
needed. The rule file mentions this only in a plan document, not in the
authoritative rule.

### 5. No guidance on `terraform-dr/`
The `terraform-dr/` directory exists but is undocumented. Agents have no
context on what it contains or when to use it vs `terraform/`.

### 6. `tailscale_acl` resource has a hardcoded `count = 0`
`tailscale.tf` has `count = 0` commented with the enable variable commented
out. This violates the enable/disable rule in `terraform-k8s.mdc` and is not
flagged anywhere.

### 7. No CI/CD documentation for agents
The GitHub Actions workflow exists but agents have no guidance on what secrets
are required, what the workflow validates, or how to debug failures.

### 8. No guidance on the `terraform-dr/` vs `terraform/` split
Agents cannot determine which directory to modify for a given task without
understanding the disaster-recovery topology.

### 9. Cursor plan files are not linked from any index
`.cursor/plans/` contains completed plan documents. Agents discovering these
files have no way to know they are historical artifacts vs active plans.

---

## What's wrong

### 1. `tailscale_acl` hardcodes `count = 0` (rule violation)
**File:** `terraform/tailscale.tf`, line 2  
**Rule violated:** "Every `helm_release` resource must be controllable via a
Terraform variable" (terraform-k8s.mdc §3). The same principle applies to all
managed resources.  
**Fix:** Restore `count = var.tailscale_operator_enabled ? 1 : 0` and remove
the hardcoded `count = 0`.

### 2. Mullvad exit node IPs are hardcoded in `tailscale_acl`
**File:** `terraform/tailscale.tf`, lines 28–34  
Hardcoded Tailscale IPs for Mullvad exit nodes will silently become stale if
nodes are rotated. There is no comment indicating how to refresh them or
whether they are still valid.  
**Fix:** Add a comment with the date last verified and the command to list
current Mullvad nodes (`tailscale exit-node list`).

### 3. `providers.tf` has a commented-out `config_path`
**File:** `terraform/providers.tf`, line 22  
`# config_path = "/home/brucewayne/k8s-homelab/.kube/config"` — a
developer-specific absolute path is committed. This is a leftover that could
mislead agents into thinking a specific path is required.  
**Fix:** Remove the commented line entirely or replace with a generic example
using `~/.kube/config`.

### 4. `main.tf` is nearly empty with a stale comment
**File:** `terraform/main.tf`  
Contains only commented-out code and a stale comment ("let's setup cloudflare
tunnel"). This is confusing — agents may think it is the intended entry point
for new resources.  
**Fix:** Either remove the file (Terraform does not require `main.tf`) or add a
brief comment explaining that resources are split by component into separate
`.tf` files.

### 5. `devbox.json` init hook is a no-op
**File:** `devbox.json`, line 14  
`"echo 'Welcome to devbox!' > /dev/null"` — the init hook does nothing useful.
A real hook should source `.env` or print the actual setup steps.  
**Fix:** Replace with a hook that checks for `.env` existence and prints a
reminder if it is missing, or sources it via `direnv`.

### 6. README documents a `mozilla/sops-action@v1` that does not exist
**File:** `README.md`, line ~130  
The `mozilla/sops-action` GitHub Action does not exist under that name/org.
The correct action is `getsops/sops-action` or manual installation.  
**Fix:** Replace with the correct action reference or remove the alternative
block.

---

## Concrete improvements to implement

### P0 — Correctness fixes (break things if left)

| # | File | Change |
|---|------|--------|
| 1 | `terraform/tailscale.tf` | Replace `count = 0` with `count = var.tailscale_operator_enabled ? 1 : 0` |
| 2 | `terraform/providers.tf` | Remove the `/home/brucewayne/…` commented path |
| 3 | `README.md` | Fix the `mozilla/sops-action` reference |

### P1 — Clarity fixes (mislead agents)

| # | File | Change |
|---|------|--------|
| 4 | `terraform/main.tf` | Remove stale comment; add one-line explanation of file-per-component layout |
| 5 | `devbox.json` | Replace no-op init hook with `.env` existence check |
| 6 | `terraform/tailscale.tf` | Add date-verified comment on Mullvad IP list |

### P2 — Missing rule files (new `.mdc` files to create)

| # | Path | Content |
|---|------|---------|
| 7 | `argocd/.cursor/rules/argocd-apps.mdc` | ArgoCD Application CRD conventions: sync policy, namespace, project, source repo pattern |
| 8 | `terraform/.cursor/rules/terraform-k8s.mdc` | Add section: AWS provider aliasing when multiple S3 credential sets are needed |

### P3 — Documentation gaps (update AGENTS.md)

| # | Section to add | Content |
|---|----------------|---------|
| 9 | `terraform-dr/` | Explain what disaster-recovery Terraform is, when to use it, and how it relates to `terraform/` |
| 10 | CI/CD | List required GitHub Actions secrets, what the workflow validates, and how to debug failures |
| 11 | Cursor plans | Note that `.cursor/plans/` files are historical artifacts, not active work items |

---

## Rule file gap analysis

| Convention | Documented in `.mdc`? | Documented in `AGENTS.md`? |
|---|---|---|
| Namespace via `create_namespace = true` | ✅ | ✅ |
| Namespace names in `locals` | ✅ | ✅ |
| Enable/disable via variable | ✅ | ✅ |
| PVC → Longhorn node selector | ✅ | ✅ |
| AWS provider aliasing for multiple S3 targets | ❌ | ❌ |
| ArgoCD Application structure | ❌ | ❌ |
| hetzner-k3s cluster config changes | ❌ | ❌ |
| `terraform-dr/` usage | ❌ | ❌ |
| Secrets never in `backend.tf` | ❌ | ✅ |
| All resources use enable variable (not just `helm_release`) | ❌ | ❌ |
