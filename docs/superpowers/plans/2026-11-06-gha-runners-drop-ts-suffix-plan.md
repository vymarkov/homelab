# Drop `ts_suffix` from GHA runner naming Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Derive ARC `runnerScaleSetName` from `var.env` only, without reading `local.ts_suffix`, keeping the same prod / non-prod strings.

**Architecture:** One ternary in `terraform/gha-runners.tf`; update the CI string grep and runner-facing docs/comments. MagicDNS `local.ts_suffix` stays untouched.

**Tech Stack:** Terraform locals, bash CI grep (`scripts/check-gha-runners.sh`), Markdown / YAML comments.

## Global Constraints

- Live names stay: `gha-runners` when `env=prod`, else `gha-runners-<env>`
- Do not edit `terraform/locals.tf` `ts_suffix` or other apps’ MagicDNS hosts
- Keep fail-closed `gha-runners-UNSET` and the Terraform name patch
- No workflow / `RUNNER_LABEL` changes

---

### Task 1: Terraform local + CI grep

**Files:**
- Modify: `terraform/gha-runners.tf`
- Modify: `scripts/check-gha-runners.sh`
- Test: `scripts/check-gha-runners.sh` (repo root, via `devbox run --` if needed)

**Interfaces:**
- Consumes: `var.env` (existing string)
- Produces: `local.gha_runner_scale_set_name` = `var.env == "prod" ? "gha-runners" : "gha-runners-${var.env}"`

- [x] **Step 1: Update the failing CI expectation first**

In `scripts/check-gha-runners.sh`, replace:

```bash
grep -F -q 'gha_runner_scale_set_name = "gha-runners${local.ts_suffix}"' "$tf"
```

with:

```bash
grep -F -q 'gha_runner_scale_set_name = var.env == "prod" ? "gha-runners" : "gha-runners-${var.env}"' "$tf"
```

- [x] **Step 2: Run check to verify it fails**

Run: `bash scripts/check-gha-runners.sh`

Expected: FAIL / non-zero (grep for the new assignment misses the old HCL)

- [x] **Step 3: Implement the ternary and comment cleanup in `terraform/gha-runners.tf`**

Replace the header comment block that mentions `gha-runners${local.ts_suffix}` / Tailscale with wording that the GitHub name is `gha-runners` on prod else `gha-runners-<env>` from `var.env` (destroy still unregisters only this cluster’s name).

Replace locals:

```hcl
  # Prod: gha-runners. Else gha-runners-<env>. Derived from var.env only
  # (not local.ts_suffix / MagicDNS).
  gha_runner_scale_set_name = var.env == "prod" ? "gha-runners" : "gha-runners-${var.env}"
```

Update both precondition `error_message` strings from `gha-runners$${ts_suffix}...` to:

```hcl
      error_message = "gha_runner_scale_set_name must be DNS-1123 and leave room for Helm suffix -gha-rs-no-permission (≤63). Shorten var.env."
```

Update the `terraform_data` comment that says `gha-runners${ts_suffix}` to say Terraform patches to `local.gha_runner_scale_set_name` (`gha-runners` / `gha-runners-<env>`).

Update output description:

```hcl
  description = "GitHub Actions runs-on / ARC runnerScaleSetName for this cluster (gha-runners on prod, else gha-runners-<env>)"
```

- [x] **Step 4: Run check to verify it passes**

Run: `bash scripts/check-gha-runners.sh`

Expected: exit 0 (other existing asserts still pass)

- [ ] **Step 5: Commit** (only if the user asked to commit)

```bash
git add terraform/gha-runners.tf scripts/check-gha-runners.sh
git commit -m "$(cat <<'EOF'
refactor(runners): derive scale-set name from var.env

Stop tying ARC runnerScaleSetName to local.ts_suffix; keep the same
prod / non-prod strings.
EOF
)"
```

---

### Task 2: Docs and Argo comments

**Files:**
- Modify: `docs/decisions/ADR-027-github-self-hosted-runners.md`
- Modify: `AGENTS.md`
- Modify: `examples/complete/README.md`
- Modify: `argocd/platform/gha-runner-scale-set/values.yaml`
- Modify: `argocd/config/features.yaml`
- Modify: `argocd/bootstrap/applicationset.yaml`
- Modify: `docs/superpowers/specs/2026-11-06-gha-runners-drop-ts-suffix-design.md` (status → implemented after code lands, optional in same commit)
- Test: `rg 'gha-runners\$\{ts_suffix\}|gha-runners\$\{local\.ts_suffix\}' --glob '!docs/superpowers/plans/**' --glob '!docs/superpowers/specs/**'` should find no runner-facing hits outside the plan/spec history if those keep old quotes; prefer zero hits in ADR-027 / AGENTS / examples / argocd after edits. Historical mention of rejected AppSet `templatePatch` reading `ts_suffix` may remain as decision history — rephrase to “cluster env suffix” if the line still implies live code uses `local.ts_suffix`.

**Interfaces:**
- Consumes: Task 1 naming rule
- Produces: Docs that describe `var.env` naming only for runners

- [x] **Step 1: Rewrite ADR-027 runner naming prose**

Replace live-decision uses of `gha-runners${ts_suffix}` / `local.ts_suffix` (same as Tailscale) with: name is **`gha-runners` when `env=prod`, else `gha-runners-<env>`**, computed in Terraform as `var.env == "prod" ? "gha-runners" : "gha-runners-${var.env}"` (not `local.ts_suffix`).

Specific spots (line numbers drift; search the strings):

- Decision summary item 7
- Options table “Scale set / ephemeral pods” cell
- Decision §2 “Scale-set name” paragraph (keep Vitaly date; drop “`local.ts_suffix` is already…”)
- “empty `ts_suffix`” → “`env=prod`”
- Consequences / tickets / risks that say `gha-runners${ts_suffix}` → `gha-runners` / `gha-runners-<env>`
- Risk “same `env` (same `ts_suffix`)” → “same `env`”
- Rejected alternative that mentions AppSet `templatePatch` reading `ts_suffix`: keep as historical option wording or say “per-cluster env name”; do not claim live code uses `local.ts_suffix`

- [x] **Step 2: Update AGENTS.md, examples README, Argo comments**

`AGENTS.md` runners bullet: Unique scale-set name `gha-runners` (prod) / `gha-runners-<env>` per cluster (`var.env`), not `ts_suffix`.

`examples/complete/README.md` runners row: Scale-set GitHub name is `gha-runners-${env}` (prod would be `gha-runners`); drop `local.ts_suffix`.

`argocd/platform/gha-runner-scale-set/values.yaml` header + line above `runnerScaleSetName`: Terraform injects `gha-runners` / `gha-runners-<env>` from `var.env`.

`argocd/config/features.yaml` comment: same.

`argocd/bootstrap/applicationset.yaml` comments (top ignore block + parameter comment ~line 85): Terraform sets `runnerScaleSetName` to `gha-runners` / `gha-runners-<env>` from `var.env`.

- [x] **Step 3: Verify no stale runner `ts_suffix` wiring claims**

Run:

```bash
rg -n 'gha-runners\$\{.*ts_suffix|local\.ts_suffix.*gha|gha.*local\.ts_suffix' \
  AGENTS.md examples/complete/README.md terraform/gha-runners.tf \
  scripts/check-gha-runners.sh argocd/platform/gha-runner-scale-set \
  argocd/config/features.yaml argocd/bootstrap/applicationset.yaml \
  docs/decisions/ADR-027-github-self-hosted-runners.md
```

Expected: no matches (or only clearly historical “rejected AppSet” prose if intentionally kept).

Run: `bash scripts/check-gha-runners.sh`  
Expected: exit 0

- [ ] **Step 4: Commit** (only if the user asked to commit)

```bash
git add docs/decisions/ADR-027-github-self-hosted-runners.md AGENTS.md \
  examples/complete/README.md argocd/platform/gha-runner-scale-set/values.yaml \
  argocd/config/features.yaml argocd/bootstrap/applicationset.yaml \
  docs/superpowers/specs/2026-11-06-gha-runners-drop-ts-suffix-design.md \
  docs/superpowers/plans/2026-11-06-gha-runners-drop-ts-suffix-plan.md
git commit -m "$(cat <<'EOF'
docs(runners): stop documenting scale-set names via ts_suffix

Align ADR-027 and comments with var.env-based gha-runners naming.
EOF
)"
```
