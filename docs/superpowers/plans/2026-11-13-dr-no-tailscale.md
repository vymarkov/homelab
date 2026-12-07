# DR without Tailscale Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Local DR `ci-e2e-offline` completes CNPG backup/restore without Tailscale, MagicDNS, or `kubectl port-forward`, while Argo proves the reduced roster is Synced+Healthy.

**Architecture:** `DR_NO_TAILSCALE=1` / `tailscale_operator_enabled=false` turns off the operator and every Tailscale Ingress, skips Pocket ID Layer-3 and coderd templates, switches Argo to `dr-*-offline` feature overlays (OIDC apps off; CNPG + Verdaccio on), and waits only on the enabled allowlist. Host Garage stays on `host.k3d.internal:19091`.

**Tech Stack:** Terraform, Argo CD ApplicationSet profiles, k3d, bash/`just`, host Docker Compose Garage.

**Spec:** [docs/superpowers/specs/2026-11-13-dr-no-tailscale-design.md](../specs/2026-11-13-dr-no-tailscale-design.md)

## Global Constraints

- No `kubectl port-forward` on the offline path (including Pocket ID).
- CI `dr-test` must **not** set `DR_NO_TAILSCALE` in this slice.
- Ask before inventing new toggles under `examples/complete/`; new vars under `examples/disaster-recovery/` and `terraform/` are in scope per the approved spec.
- Every Tailscale Ingress `count` must include `var.tailscale_operator_enabled`.
- Offline Argo roster disables Pocket ID, Homepage, Coder, Backstage, OneTimeSecret (and Hermes if present); keeps CNPG, SOPS, Reloader, Verdaccio.
- `host.k3d.internal` is only for pod→host (Garage); app proof is Argo health (+ optional later hairpin smoke, not required for green restore-check).

## File map

| File | Responsibility |
| --- | --- |
| `terraform/*.tf` Ingress resources | Gate on `tailscale_operator_enabled` |
| `terraform/variables.tf` | Allow `dr-source-offline` / `dr-recovery-offline` profiles |
| `examples/disaster-recovery/variables.tf` + `main.tf` | Wire `tailscale_operator_enabled`; pick offline profile when false |
| `argocd/config/features.dr-source-offline.yaml` | Overlay: OIDC apps off; CNPG host-s3 + Verdaccio on |
| `argocd/config/features.dr-recovery-offline.yaml` | Same + recovery CNPG values |
| `argocd/profiles/dr-source-offline/` + `dr-recovery-offline/` | Point ApplicationSet at offline features files |
| `examples/disaster-recovery/scripts/provision.sh` | Honor `DR_NO_TAILSCALE`; no PF/MagicDNS wait |
| `examples/disaster-recovery/scripts/wait-argo-healthy.sh` | `ARGO_WAIT_APPS` allowlist |
| `examples/disaster-recovery/justfile` | `ci-e2e-offline` |
| `examples/disaster-recovery/tests/isolation.sh` | Assert offline wiring; CI not offline |
| `examples/disaster-recovery/README.md` | Document local offline path |

---

### Task 1: Gate Tailscale Ingress on `tailscale_operator_enabled`

**Files:**
- Modify: `terraform/pocket-id.tf` (`pocket_id_tailscale`)
- Modify: `terraform/argocd.tf` (`argocd_tailscale`)
- Modify: `terraform/backstage.tf` (`backstage_tailscale`)
- Modify: `terraform/coder.tf` (`coder_tailscale`)
- Modify: `terraform/verdaccio.tf` (`verdaccio_tailscale`)
- Modify: `terraform/atuin.tf` (`atuin_tailscale`)
- Modify: `terraform/homepage.tf` (`homepage_tailscale` — currently **no** `count`; add `count = var.tailscale_operator_enabled ? 1 : 0` and index references `[0]` where needed)
- Test: `examples/disaster-recovery/tests/isolation.sh` (new greps)

**Interfaces:**
- Consumes: existing `var.tailscale_operator_enabled`
- Produces: no Ingress objects when operator is false

- [ ] **Step 1: Write failing isolation asserts**

Add to `examples/disaster-recovery/tests/isolation.sh` (near other terraform greps):

```bash
for f in pocket-id argocd backstage coder verdaccio atuin homepage; do
  # Each Tailscale Ingress count must require tailscale_operator_enabled
  :
done
# Concrete checks (homepage included):
grep -Fq 'tailscale_operator_enabled' "$root/terraform/pocket-id.tf" \
  || fail "pocket-id Ingress must gate on tailscale_operator_enabled"
awk '/resource "kubernetes_ingress_v1" "pocket_id_tailscale"/,/^}/' \
  "$root/terraform/pocket-id.tf" | grep -q 'tailscale_operator_enabled' \
  || fail "pocket_id_tailscale count must include tailscale_operator_enabled"
awk '/resource "kubernetes_ingress_v1" "homepage_tailscale"/,/^}/' \
  "$root/terraform/homepage.tf" | grep -q 'count' \
  || fail "homepage_tailscale must have count gated on tailscale_operator_enabled"
awk '/resource "kubernetes_ingress_v1" "homepage_tailscale"/,/^}/' \
  "$root/terraform/homepage.tf" | grep -q 'tailscale_operator_enabled' \
  || fail "homepage_tailscale count must include tailscale_operator_enabled"
# Repeat awk pattern for argocd_tailscale, backstage_tailscale, coder_tailscale,
# verdaccio_tailscale, atuin_tailscale in their files.
```

- [ ] **Step 2: Run isolation to verify fail**

Run: `just --justfile examples/disaster-recovery/justfile test-isolation`  
Expected: FAIL on homepage/pocket-id Ingress gating

- [ ] **Step 3: Implement Ingress `count` gates**

For each resource, AND the existing enable flag with `var.tailscale_operator_enabled`, e.g.:

```hcl
count = var.argocd_enabled && var.tailscale_operator_enabled ? 1 : 0
# verdaccio:
count = var.verdaccio_enabled && var.tailscale_operator_enabled ? 1 : 0
# homepage (was uncounted):
count = var.tailscale_operator_enabled ? 1 : 0
```

Update any `kubernetes_ingress_v1.homepage_tailscale` references to `[0]` if required. Leave the existing `moved` blocks; do not invent new state surgery unless plan fails on a live workspace (document in commit if needed).

- [ ] **Step 4: Re-run isolation**

Run: `just --justfile examples/disaster-recovery/justfile test-isolation`  
Expected: PASS (or only fail on later tasks’ asserts not yet added)

- [ ] **Step 5: Commit**

```bash
git add terraform/pocket-id.tf terraform/argocd.tf terraform/backstage.tf \
  terraform/coder.tf terraform/verdaccio.tf terraform/atuin.tf terraform/homepage.tf \
  examples/disaster-recovery/tests/isolation.sh
git commit -m "$(cat <<'EOF'
fix(terraform): gate Tailscale Ingress on operator enabled

EOF
)"
```

---

### Task 2: Wire `tailscale_operator_enabled` through DR and select offline profile

**Files:**
- Modify: `examples/disaster-recovery/variables.tf`
- Modify: `examples/disaster-recovery/main.tf`
- Modify: `terraform/variables.tf` (`argocd_features_profile` validation)
- Test: isolation greps

**Interfaces:**
- Consumes: `var.tailscale_operator_enabled` (DR root) → `module.k8s`
- Produces: when false, `argocd_features_profile` is `dr-source-offline` / `dr-recovery-offline`

- [ ] **Step 1: Failing isolation for DR wire-up**

```bash
grep -Fq 'tailscale_operator_enabled' "$dr/variables.tf" \
  || fail "DR must declare tailscale_operator_enabled"
grep -Fq 'tailscale_operator_enabled' "$dr/main.tf" \
  || fail "DR main.tf must pass tailscale_operator_enabled to module.k8s"
grep -Fq 'dr-source-offline' "$root/terraform/variables.tf" \
  || fail "argocd_features_profile must allow dr-source-offline"
```

- [ ] **Step 2: Run isolation — expect FAIL**

Run: `just --justfile examples/disaster-recovery/justfile test-isolation`

- [ ] **Step 3: Add DR variable (default `true`)**

In `examples/disaster-recovery/variables.tf`:

```hcl
variable "tailscale_operator_enabled" {
  description = "Deploy Tailscale operator + Ingress. Set false for DR_NO_TAILSCALE / offline CNPG path."
  type        = bool
  default     = true
}
```

In `main.tf` replace hardcoded `true`:

```hcl
tailscale_operator_enabled = var.tailscale_operator_enabled
```

Change `locals.dr` profiles:

```hcl
dr = {
  source = {
    argocd_features_profile   = var.tailscale_operator_enabled ? "dr-source" : "dr-source-offline"
    postgresql_backup_enabled = true
  }
  recovery = {
    argocd_features_profile   = var.tailscale_operator_enabled ? "dr-recovery" : "dr-recovery-offline"
    postgresql_backup_enabled = true
  }
}
```

Expand `terraform/variables.tf` validation list to include `dr-source-offline` and `dr-recovery-offline`.

- [ ] **Step 4: Validate**

Run:

```bash
just --justfile examples/disaster-recovery/justfile test-isolation
terraform -chdir=examples/disaster-recovery validate
```

Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add examples/disaster-recovery/variables.tf examples/disaster-recovery/main.tf \
  terraform/variables.tf examples/disaster-recovery/tests/isolation.sh
git commit -m "$(cat <<'EOF'
feat(dr): wire tailscale_operator_enabled and offline Argo profiles

EOF
)"
```

---

### Task 3: Offline Argo features overlays + profiles

**Files:**
- Create: `argocd/config/features.dr-source-offline.yaml`
- Create: `argocd/config/features.dr-recovery-offline.yaml`
- Create: `argocd/profiles/dr-source-offline/kustomization.yaml`
- Create: `argocd/profiles/dr-recovery-offline/kustomization.yaml`
- Test: isolation file existence + disable greps

**Interfaces:**
- Consumes: same CNPG host-s3 / recovery valueFiles as `features.dr-source.yaml` / `features.dr-recovery.yaml`
- Produces: overlay that disables OIDC/TS-facing apps; keeps CNPG + Verdaccio

- [ ] **Step 1: Failing isolation for overlay files**

```bash
[[ -f "$root/argocd/config/features.dr-source-offline.yaml" ]] \
  || fail "missing features.dr-source-offline.yaml"
[[ -f "$root/argocd/profiles/dr-source-offline/kustomization.yaml" ]] \
  || fail "missing profiles/dr-source-offline"
grep -Fq 'platform-pocket-id' "$root/argocd/config/features.dr-source-offline.yaml" \
  || fail "offline overlay must disable platform-pocket-id"
```

- [ ] **Step 2: Run isolation — expect FAIL**

- [ ] **Step 3: Write features overlays**

`features.dr-source-offline.yaml` (minimum):

```yaml
# Offline DR source: no Tailscale/OIDC apps. CNPG → host Garage.
- name: platform-cnpg-cluster-helm
  enabled: "true"
  valueFiles:
    - values-dr-host-s3.yaml
- name: app-verdaccio
  enabled: "true"
- name: platform-pocket-id
  enabled: "false"
- name: platform-pocket-id-database
  enabled: "false"
- name: platform-pocket-id-secrets
  enabled: "false"
- name: app-homepage
  enabled: "false"
- name: platform-coder
  enabled: "false"
- name: platform-coder-database
  enabled: "false"
- name: platform-coder-secrets
  enabled: "false"
- name: app-backstage
  enabled: "false"
- name: app-backstage-db-role
  enabled: "false"
- name: app-backstage-secrets
  enabled: "false"
- name: app-onetimesecret
  enabled: "false"
- name: app-onetimesecret-database
  enabled: "false"
- name: app-onetimesecret-secrets
  enabled: "false"
```

`features.dr-recovery-offline.yaml`: same disables + CNPG recovery valueFiles copied from `features.dr-recovery.yaml` (host-s3 + `values-dr-recovery.yaml`).

Copy `argocd/profiles/dr-source/kustomization.yaml` → `dr-source-offline`, replace features path with `features.dr-source-offline.yaml`. Same for recovery. Keep the same `refactor/examples-dr` revision pins as sibling profiles (or whatever those profiles currently use on this branch).

- [ ] **Step 4: Isolation PASS for new files**

Also assert Verdaccio stays enabled and pocket-id is `"false"`.

- [ ] **Step 5: Commit**

```bash
git add argocd/config/features.dr-source-offline.yaml \
  argocd/config/features.dr-recovery-offline.yaml \
  argocd/profiles/dr-source-offline argocd/profiles/dr-recovery-offline \
  examples/disaster-recovery/tests/isolation.sh
git commit -m "$(cat <<'EOF'
feat(argocd): add dr-*-offline profiles without OIDC apps

EOF
)"
```

---

### Task 4: `provision.sh` honors `DR_NO_TAILSCALE` (no port-forward / MagicDNS)

**Files:**
- Modify: `examples/disaster-recovery/scripts/provision.sh`
- Test: isolation greps for `DR_NO_TAILSCALE` and absence of port-forward when that path runs

**Interfaces:**
- Consumes: env `DR_NO_TAILSCALE=1`
- Produces: apply vars: `tailscale_operator_enabled=false`, OIDC/coder/backstage/OTS/mailpit false; skips Pocket ID PF and MagicDNS waits

- [ ] **Step 1: Failing isolation**

```bash
grep -Fq 'DR_NO_TAILSCALE' "$prov" \
  || fail "provision.sh must honor DR_NO_TAILSCALE"
```

- [ ] **Step 2: Run — expect FAIL**

- [ ] **Step 3: Implement**

Near the Layer-3 / greenfield block, before Pocket ID waits:

```bash
if [[ "${DR_NO_TAILSCALE:-}" == "1" ]]; then
  echo "DR_NO_TAILSCALE=1: operator off, no Layer-3, offline Argo profile"
  export DR_SKIP_LAYER3_OIDC=1
  # Merge into every apply() for this provision invocation:
  tf_vars+=(
    -var='tailscale_operator_enabled=false'
    -var='pocketid_oidc_enabled=false'
    -var='coder_template_enabled=false'
    -var='coder_enabled=false'
    -var='backstage_enabled=false'
    -var='onetimesecret_enabled=false'
    -var='mailpit_enabled=false'
  )
fi
```

When `DR_NO_TAILSCALE=1`, **do not** call `start_pocket_id_port_forward` / `wait_pocket_id_api` / MagicDNS wait. Use the existing `DR_SKIP_LAYER3_OIDC` branch (or equivalent) so Layer-3 apply is skipped. Remove reliance on port-forward for the offline path entirely (TS-on path may keep PF until a follow-up; offline must not use it).

Set `ARGO_WAIT_APPS` default for offline if not already set (Task 5 list), e.g.:

```bash
export ARGO_WAIT_APPS="${ARGO_WAIT_APPS:-platform-cnpg-operator,platform-cnpg-cluster,platform-cnpg-cluster-helm,platform-sops-secrets-operator,platform-reloader,app-verdaccio}"
```

(Adjust names to match actual Application names in-cluster.)

- [ ] **Step 4: `bash -n` + isolation PASS**

- [ ] **Step 5: Commit**

```bash
git add examples/disaster-recovery/scripts/provision.sh \
  examples/disaster-recovery/tests/isolation.sh
git commit -m "$(cat <<'EOF'
feat(dr): provision offline path without Tailscale or port-forward

EOF
)"
```

---

### Task 5: `wait-argo-healthy.sh` allowlist via `ARGO_WAIT_APPS`

**Files:**
- Modify: `examples/disaster-recovery/scripts/wait-argo-healthy.sh`
- Test: small unit-style check in isolation (grep) + optional dry logic comment

**Interfaces:**
- Consumes: `ARGO_WAIT_APPS` comma-separated names; empty = all apps (current behavior)
- Produces: wait only listed Applications

- [ ] **Step 1: Failing isolation**

```bash
grep -Fq 'ARGO_WAIT_APPS' "$wait_argo" \
  || fail "wait-argo-healthy.sh must honor ARGO_WAIT_APPS"
```

- [ ] **Step 2: Run — expect FAIL**

- [ ] **Step 3: Implement**

```bash
# After loading app names:
if [[ -n "${ARGO_WAIT_APPS:-}" ]]; then
  IFS=',' read -r -a want <<< "${ARGO_WAIT_APPS}"
  filtered=()
  for name in "${apps[@]}"; do
    for w in "${want[@]}"; do
      [[ "$name" == "$w" ]] && filtered+=("$name")
    done
  done
  apps=("${filtered[@]}")
  echo "ARGO_WAIT_APPS active (${#apps[@]} apps)"
fi
```

If allowlist is set and after filter `apps` is empty, fail with a clear error (do not succeed vacuously).

- [ ] **Step 4: Isolation PASS**

- [ ] **Step 5: Commit**

```bash
git add examples/disaster-recovery/scripts/wait-argo-healthy.sh \
  examples/disaster-recovery/tests/isolation.sh
git commit -m "$(cat <<'EOF'
feat(dr): allow ARGO_WAIT_APPS filter for offline waits

EOF
)"
```

---

### Task 6: `just ci-e2e-offline` + isolation CI guard

**Files:**
- Modify: `examples/disaster-recovery/justfile`
- Modify: `examples/disaster-recovery/tests/isolation.sh`
- Modify: `examples/disaster-recovery/README.md`

**Interfaces:**
- Consumes: Task 4–5 behavior
- Produces: documented local recipe; CI workflow must not set `DR_NO_TAILSCALE`

- [ ] **Step 1: Failing isolation**

```bash
grep -Fq 'ci-e2e-offline' "$jf" \
  || fail "justfile must declare ci-e2e-offline"
if grep -Fq 'DR_NO_TAILSCALE' "$wf"; then
  fail "dr-test workflow must not set DR_NO_TAILSCALE in this slice"
fi
```

- [ ] **Step 2: Run — expect FAIL on missing recipe**

- [ ] **Step 3: Add recipe**

```just
# Offline CNPG DR: no Tailscale operator / MagicDNS / port-forward.
[group('dr')]
ci-e2e-offline:
    #!/usr/bin/env bash
    set -euo pipefail
    export DR_NO_TAILSCALE=1
    just --justfile {{justfile()}} ci-e2e
```

README: short “Offline (no Tailscale)” section pointing at `just ci-e2e-offline` and the disable set.

- [ ] **Step 4: Isolation PASS**

- [ ] **Step 5: Commit**

```bash
git add examples/disaster-recovery/justfile \
  examples/disaster-recovery/tests/isolation.sh \
  examples/disaster-recovery/README.md
git commit -m "$(cat <<'EOF'
feat(dr): add ci-e2e-offline for local no-Tailscale restore

EOF
)"
```

---

### Task 7: Local live verify (manual gate)

**Files:** none (evidence only)

**Interfaces:**
- Consumes: Tasks 1–6 on a machine with Docker + k3d
- Produces: PASS `restore-check` without Tailscale

- [ ] **Step 1: Ensure Docker/k3d available**

Run: `docker info && k3d version`  
If unavailable: stop and report — do not claim success.

- [ ] **Step 2: Run offline e2e**

```bash
export ARGOCD_TARGET_REVISION="$(git rev-parse --abbrev-ref HEAD)"
just --justfile examples/disaster-recovery/justfile ci-e2e-offline
```

Expected: ends with restore-check success; logs show `DR_NO_TAILSCALE=1`; no `port-forward` / MagicDNS wait.

- [ ] **Step 3: Teardown**

```bash
just --justfile examples/disaster-recovery/justfile destroy-all || true
k3d cluster delete k3d-dr-source k3d-dr-recovery || true
```

- [ ] **Step 4: Commit nothing unless scripts needed tiny fixes; if fixes, commit with `fix(dr): …`**

---

## Spec coverage self-check

| Spec requirement | Task |
| --- | --- |
| Gate TS Ingress on operator | 1 |
| `tailscale_operator_enabled` wire + offline profile names | 2 |
| Offline Argo overlay disables OIDC set; CNPG+Verdaccio on | 3 |
| `DR_NO_TAILSCALE` provision; no PF/MagicDNS | 4 |
| Wait allowlist | 5 |
| `ci-e2e-offline` + CI not offline | 6 |
| Local restore-check PASS | 7 |
| No CI default change | 6 isolation |

## Placeholder scan

No TBD/TODO left in task steps.
