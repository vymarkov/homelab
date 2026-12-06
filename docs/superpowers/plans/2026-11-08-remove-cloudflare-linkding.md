# Remove Cloudflare and Linkding Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Delete Cloudflare and Linkding from Terraform, Argo CD, examples wrappers, secrets, and live docs/ADR inventories in one-shot change.

**Architecture:** Pure deletion — remove files, delete TF provider/vars, strip module inputs, re-encrypt secrets, patch live docs inventories. No state destroy runbook needed.

**Tech Stack:** Git operations, SOPS for secrets re-encryption

**Spec:** docs/superpowers/specs/2026-11-08-remove-cloudflare-linkding-design.md

## Global Constraints

- Single one-shot PR (not phased)
- No new ADR
- Assume never applied / already gone — no destroy runbook
- Keep `hashicorp/random` provider (used by other apps)
- Leave finished plans/specs and historical ADR-001 untouched

## Review Focus

- Cloudflare provider block still present in `terraform/providers.tf` after deleting `cloudflare-tunnel.tf` / `linkding.tf` — ensure `required_providers` entry and `provider "cloudflare"` block are both removed
- Cloudflare/Linkding variables still in `terraform/variables.tf` after deleting the TF files that reference them — remove all five var blocks (lines 1-24)
- `examples/disaster-recovery/main.tf` still passes Cloudflare/Linkding passthrough vars to the root module — remove those lines
- `examples/complete/secrets.enc.yaml` still has the `cloudflare:` key after re-encryption — verify the re-encrypt step actually drops it
- `docs/best-practices/terraform-k8s.md` still has Linkding enable/disable code examples after a shallow edit — replace with generic `<app>` placeholder, not a real app
- ADR-002 / ADR-003 current platform inventories still list Linkding in the ownership diagram — remove those entries from the inventory, keep Decision history
- Argo profile overlays reintroduce `app-linkding` — grep `features*.yaml` to confirm no profile references Linkding

---

### Task 1: Delete Argo CD Linkding entry + paths

**Files:**
- Delete: `argocd/apps/linkding/values.yaml`
- Delete: `argocd/apps/stubs/linkding/placeholder-configmap.yaml`
- Delete: `argocd/apps/linkding/` (directory)
- Delete: `argocd/apps/stubs/linkding/` (directory)
- Modify: `argocd/config/features.yaml:115-124` — remove `app-linkding` entry

**Interfaces:**
- Consumes: none
- Produces: no `app-linkding` in features.yaml, no `argocd/apps/linkding/` or `argocd/apps/stubs/linkding/`

- [ ] **Step 1: Delete Argo Linkding app paths**

Delete `argocd/apps/linkding/` directory and `argocd/apps/stubs/linkding/` directory.

- [ ] **Step 2: Remove app-linkding from features.yaml**

In `argocd/config/features.yaml`, remove the `app-linkding` entry (lines 115-124):

```yaml
# Remove this block entirely:
- name: app-linkding
  enabled: "false"
  chart: linkding
  sourcePath: argocd/apps/linkding
  namespace: linkding
```

- [ ] **Step 3: Verify no profile overlay references Linkding**

Run: `grep -r linkding argocd/profiles/`
Expected: no output (no profile overlay references Linkding)

- [ ] **Step 4: Commit**

```bash
git rm -r argocd/apps/linkding/ argocd/apps/stubs/linkding/
git checkout -- argocd/config/features.yaml  # reset, then edit
git add argocd/config/features.yaml
git commit -m "chore(argocd): remove app-linkding entry and paths"
```

---

### Task 2: Delete Terraform Linkding/Cloudflare resources and provider/vars

**Files:**
- Delete: `terraform/cloudflare-tunnel.tf`
- Delete: `terraform/linkding.tf`
- Modify: `terraform/providers.tf:8-14` — remove Cloudflare from `required_providers`
- Modify: `terraform/providers.tf:52-53` — remove `provider "cloudflare"` block
- Modify: `terraform/variables.tf` — remove 5 variable blocks (lines 1-24)
- Modify: `terraform/main.tf:7` — remove Cloudflare tunnel comment

**Interfaces:**
- Consumes: none
- Produces: no Cloudflare provider, no Cloudflare/Linkding TF resources, no Cloudflare/Linkding TF vars

- [ ] **Step 1: Delete Cloudflare tunnel and Linkding TF files**

```bash
git rm terraform/cloudflare-tunnel.tf terraform/linkding.tf
```

- [ ] **Step 2: Remove Cloudflare from required_providers in providers.tf**

In `terraform/providers.tf`, remove the Cloudflare entry from `required_providers`:

```hcl
# Remove this block:
cloudflare = {
  source  = "cloudflare/cloudflare"
  version = "~> 4.0"
}
```

- [ ] **Step 3: Remove provider "cloudflare" block from providers.tf**

Delete the `provider "cloudflare"` block (lines 52-53):

```hcl
provider "cloudflare" {
  api_token = var.cloudflare_api_token
}
```

- [ ] **Step 4: Remove Cloudflare/Linkding variables from variables.tf**

Delete the following variable blocks from `terraform/variables.tf` (lines 1-24):

- `cloudflare_api_token`
- `cloudflare_account_id`
- `cloudflare_zone_id`
- `linkding_enabled`
- `linkding_hostname`

- [ ] **Step 5: Remove Cloudflare tunnel comment from main.tf**

In `terraform/main.tf`, delete line 7: `# let's setup cloudflare tunnel`

- [ ] **Step 6: Verify no Cloudflare/Linkding in remaining TF files**

Run: `grep -rn cloudflare terraform/ | grep -v '.terraform'`
Expected: no output

Run: `grep -rn linkding terraform/ | grep -v '.terraform'`
Expected: no output

- [ ] **Step 7: Commit**

```bash
git add terraform/
git commit -m "chore(terraform): remove Cloudflare tunnel, Linkding resources and provider"
```

---

### Task 3: Update examples wrappers + re-encrypt secrets

**Files:**
- Modify: `examples/complete/main.tf` — remove Cloudflare/Linkding module inputs (lines 18, 51-53)
- Delete: `cloudflare` key from `examples/complete/secrets.enc.yaml` (lines 3-4)
- Modify: `examples/complete/README.md` — remove Cloudflare row from secrets table (line 83)
- Modify: `examples/disaster-recovery/main.tf` — remove Cloudflare/Linkding passthrough vars (lines 5-7, 10)
- Modify: `examples/disaster-recovery/variables.tf` — remove 5 variable blocks (lines 1-24)

**Interfaces:**
- Consumes: none
- Produces: no Cloudflare/Linkding module inputs in examples, no `cloudflare` key in secrets

- [ ] **Step 1: Remove Cloudflare/Linkding inputs from examples/complete/main.tf**

Delete these lines from `examples/complete/main.tf`:

```hcl
# Remove:
cloudflare_api_token = local.secrets.cloudflare.api_token
cloudflare_account_id = "placeholder"
cloudflare_zone_id    = "placeholder"
linkding_hostname     = "linkding.localhost"
```

- [ ] **Step 2: Remove cloudflare key from secrets.enc.yaml**

Delete lines 3-4 from `examples/complete/secrets.enc.yaml`:

```yaml
cloudflare:
    api_token: ENC[...]
```

Then re-encrypt the file with the existing age key:

```bash
devbox run -- sops -e examples/complete/secrets.enc.yaml > examples/complete/secrets.enc.yaml.tmp && mv examples/complete/secrets.enc.yaml.tmp examples/complete/secrets.enc.yaml
```

Or use the project's decrypt helper in reverse. Verify the `cloudflare` key is gone.

- [ ] **Step 3: Remove Cloudflare row from examples/complete/README.md**

In `examples/complete/README.md`, delete the Cloudflare secrets table row (line 83):

```markdown
| `cloudflare.api_token` | Cloudflare provider / tunnel inputs |
```

- [ ] **Step 4: Remove Cloudflare/Linkding from examples/disaster-recovery/variables.tf**

Delete the 5 variable blocks (lines 1-24):

- `cloudflare_api_token`
- `cloudflare_account_id`
- `cloudflare_zone_id`
- `linkding_enabled`
- `linkding_hostname`

- [ ] **Step 5: Remove Cloudflare/Linkding passthrough from examples/disaster-recovery/main.tf**

Delete these lines from `examples/disaster-recovery/main.tf`:

```hcl
# Remove:
cloudflare_api_token  = var.cloudflare_api_token
cloudflare_account_id = var.cloudflare_account_id
cloudflare_zone_id    = var.cloudflare_zone_id
# and:
linkding_hostname = var.linkding_hostname
```

- [ ] **Step 6: Commit**

```bash
git add examples/
git commit -m "chore(examples): remove Cloudflare/Linkding from wrappers and secrets"
```

---

### Task 4: Patch live docs / ADR inventories

**Files:**
- Modify: `docs/best-practices/terraform-k8s.md` — replace Linkding enable/disable examples with `<app>` placeholder
- Modify: `docs/decisions/ADR-002-argocd-gitops-minimal-terraform.md` — remove Linkding from current platform inventory (lines 67, 230)
- Modify: `docs/decisions/ADR-013-homepage-dashboard.md` — remove Linkding from inventory (line 14)
- Modify: `docs/decisions/ADR-019-shared-platform-namespaces.md` — remove `linkding` from namespace list (line 11)
- Modify: `docs/decisions/ADR-026-verdaccio-npm-registry.md` — remove `app-linkding` from list (line 174)

**Interfaces:**
- Consumes: none
- Produces: no live docs prescribe Cloudflare/Linkding; Decision history preserved

- [ ] **Step 1: Replace Linkding examples in terraform-k8s.md**

In `docs/best-practices/terraform-k8s.md`, replace all Linkding enable/disable code examples (lines 78-139, 239, 254) with a generic `<app>` placeholder. Do not retarget to another real app.

- [ ] **Step 2: Update ADR-002 current platform inventory**

In `docs/decisions/ADR-002-argocd-gitops-minimal-terraform.md`:
- Remove `Linkding + cloudflared` from current platform inventory (line 67)
- Remove `app-linkding` from the ArgoCD manifest list (line 230)
- Keep Decision history section untouched

- [ ] **Step 3: Update ADR-013 inventory**

In `docs/decisions/ADR-013-homepage-dashboard.md`:
- Remove `Linkding, Plex, Transmission disabled` from inventory (line 14)
- Keep the rest of the document untouched

- [ ] **Step 4: Update ADR-019 namespace list**

In `docs/decisions/ADR-019-shared-platform-namespaces.md`:
- Remove `linkding` from the namespace list (line 11): change `` (`homepage`, `linkding`, `atuin`, `pocket-id`, ...) `` to `` (`homepage`, `atuin`, `pocket-id`, ...) ``

- [ ] **Step 5: Update ADR-026 list**

In `docs/decisions/ADR-026-verdaccio-npm-registry.md`:
- Remove `app-linkding` from the list (line 174)

- [ ] **Step 6: Verify with targeted search**

Run: `grep -rn cloudflare terraform/ examples/ argocd/ docs/best-practices/ --include="*.tf" --include="*.md" | grep -v '.terraform' | grep -v 'ADR-001'`
Expected: no remaining prescriptions of Cloudflare/Linkding (ADR-001 is out of scope)

Run: `grep -rn linkding docs/decisions/ --include="*.md"`
Expected: only historical Decision history mentions remain (not current platform inventory)

- [ ] **Step 7: Commit**

```bash
git add docs/
git commit -m "docs: remove Cloudflare/Linkding from live docs and ADR inventories"
```

---

### Task 5: Verify

**Files:** none (verification only)

**Interfaces:**
- Consumes: none
- Produces: all 5 success criteria from spec pass

- [ ] **Step 1: Verify no Cloudflare provider/resources/vars remain**

Run: `grep -rn cloudflare terraform/ examples/ --include="*.tf"`
Expected: no output

- [ ] **Step 2: Verify no Linkding Helm/cloudflared TF resources remain**

Run: `grep -rn linkding terraform/ --include="*.tf"`
Expected: no output

- [ ] **Step 3: Verify no Argo app-linkding remains**

Run: `grep -rn app-linkding argocd/`
Expected: no output

- [ ] **Step 4: Verify examples/complete init succeeds**

Run: `terraform -chdir=examples/complete init`
Expected: succeeds without Cloudflare provider; plan does not require Cloudflare/Linkding inputs

- [ ] **Step 5: Final comprehensive search**

Run: `grep -rn -i 'cloudflare\|linkding' terraform/ examples/ argocd/ docs/best-practices/ docs/decisions/ --include="*.tf" --include="*.md" --include="*.yaml" | grep -v 'ADR-001' | grep -v 'finished plans' | grep -v 'historical'`
Expected: no remaining prescriptions of Cloudflare/Linkding (only intentional historical leftovers)

---

## PR structure

One commit per task (5 commits total), submitted as a single PR:

1. `chore(argocd): remove app-linkding entry and paths`
2. `chore(terraform): remove Cloudflare tunnel, Linkding resources and provider`
3. `chore(examples): remove Cloudflare/Linkding from wrappers and secrets`
4. `docs: remove Cloudflare/Linkding from live docs and ADR inventories`
5. (no commit — verification only)

"Plan complete and saved to `docs/superpowers/plans/2026-11-08-remove-cloudflare-linkding.md`. Please review the plan. Which execution approach would you prefer?

- **Subagent-driven** - A fresh subagent implements each task and a fresh reviewer checks it before the next one starts, then a whole-branch review at the end. Most thorough; costs a fresh context per task and per review.
- **Native** - I implement every task myself in this session, the way this harness runs work, then one fresh reviewer on the most capable model checks the whole branch. Cheapest and fastest; no independent review until the end. Runs well with a mid-tier session model, since the plan carries the design.

**For this plan I recommend Native, because** the tasks are pure deletions with no cross-dependencies — each task operates on independent file sets (Argo → Terraform → Examples → Docs) and the verification steps are straightforward grep checks. Does the plan capture what you want, and which approach should we use?"
