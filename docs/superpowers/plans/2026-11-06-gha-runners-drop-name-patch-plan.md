# Drop GHA runnerScaleSetName Terraform patch Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Remove the fail-closed UNSET + `local-exec` name patch; fix `runnerScaleSetName` to `gha-runners` in Git Helm values.

**Architecture:** One shared GitHub scale-set name in `argocd/platform/gha-runner-scale-set/values.yaml`. Terraform keeps namespaces + PAT Secret only. ApplicationSet no longer injects or ignores helm parameters for the name. Operational rule: enable runners on one cluster at a time.

**Tech Stack:** Argo CD ApplicationSet / Helm values, Terraform `kubernetes_*`, bash CI (`scripts/check-gha-runners.sh`).

## Global Constraints

- Fixed name: `gha-runners` (not per-`env`, not `gha-runners-UNSET`)
- Delete patch script and all TF/AppSet wiring that exists only for the patch
- Official chart reads Helm value only (no ConfigMap injection)
- Overlays may only set `enabled` (ADR-026)
- Commit only when the user asks (plan steps may stage commits as optional)

---

### Task 1: Flip CI asserts to expect fixed `gha-runners` (no patch)

**Files:**
- Modify: `scripts/check-gha-runners.sh`
- Modify: `scripts/check-homepage-appset.sh` (UNSET parameter assert)
- Modify: `.github/workflows/homepage-checks.yaml` (path filters for deleted script)
- Test: `bash scripts/check-gha-runners.sh` (expect fail until Task 2)

**Interfaces:**
- Consumes: none
- Produces: CI contract — values name `gha-runners`; no patch script / UNSET / `terraform_data` greps

- [ ] **Step 1: Update `scripts/check-gha-runners.sh` asserts**

Remove `placeholder=gha-runners-UNSET` and replace name/patch asserts.

Delete these lines / blocks:

```bash
placeholder=gha-runners-UNSET
grep -F -q 'gha_runner_scale_set_name = var.env == "prod" ? "gha-runners" : "gha-runners-${var.env}"' "$tf"
grep -q 'ignoreApplicationDifferences' "$appset"
grep -F -q "value: $placeholder" "$appset"
grep -q 'scripts/patch-gha-runner-scale-set-name.sh' "$tf"
grep -q 'gha_runner_scale_set_patch_enabled' "$tf"
grep -q 'argocd_root_app_enabled' "$tf"
grep -F -q 'PruneLast=true' "$appset"
grep -q 'patch-gha-runner-scale-set-name.sh' .github/workflows/homepage-checks.yaml
if grep -q 'echo .*skip runnerScaleSetName' "$tf" scripts/patch-gha-runner-scale-set-name.sh; then
  ...
fi
```

Add / keep:

```bash
grep -q 'variable "github_actions_runners_enabled"' "$tf"
# ... existing Secret/NP/PSA greps stay ...

# Must not reintroduce the patch
if grep -q 'patch-gha-runner-scale-set-name' "$tf" scripts/check-gha-runners.sh .github/workflows/homepage-checks.yaml 2>/dev/null; then
  # only fail if terraform still references the script:
  :
fi
if grep -q 'patch-gha-runner-scale-set-name.sh' "$tf"; then
  echo "terraform must not call patch-gha-runner-scale-set-name.sh" >&2
  exit 1
fi
if grep -q 'terraform_data" "gha_runner_scale_set_helm_name"' "$tf" || grep -q 'gha_runner_scale_set_helm_name' "$tf"; then
  echo "terraform_data.gha_runner_scale_set_helm_name must be removed" >&2
  exit 1
fi
if grep -q 'kubernetes_config_map_v1" "gha_runner_scale_set"' "$tf"; then
  echo "ConfigMap gha_runner_scale_set must be removed" >&2
  exit 1
fi

[[ "$(yq -r '.runnerScaleSetName' "$values")" == "gha-runners" ]]
```

Change helm template name check from `$placeholder` to `gha-runners`:

```bash
ars_name=$(yq -r 'select(.kind == "AutoscalingRunnerSet") | .metadata.name' "$tmpdir/scaleset.yaml")
[[ "$ars_name" == "gha-runners" ]] || {
  echo "AutoscalingRunnerSet name is $ars_name (want gha-runners)" >&2
  exit 1
}
```

Keep the `--set runnerScaleSetName="$long_name"` length probe (still valid for Helm override / DNS-1123 room).

Remove uppercase placeholder check:

```bash
[[ "$name_from_values" == "$placeholder" ]]
[[ "$name_from_values" == *[[:upper:]]* ]]
```

- [ ] **Step 2: Update `scripts/check-homepage-appset.sh`**

Find the assert that requires AppSet rendered parameters `runnerScaleSetName` / `gha-runners-UNSET` and **delete** that assert (parameters block will be gone). Do not require UNSET.

- [ ] **Step 3: Drop patch script from workflow path filters**

In `.github/workflows/homepage-checks.yaml`, remove both path entries:

```yaml
- scripts/patch-gha-runner-scale-set-name.sh
```

- [ ] **Step 4: Run check — expect failure**

Run: `bash scripts/check-gha-runners.sh`

Expected: non-zero (values still `gha-runners-UNSET` and/or TF still has patch resources)

- [ ] **Step 5: Commit** (only if user asked)

```bash
git add scripts/check-gha-runners.sh scripts/check-homepage-appset.sh .github/workflows/homepage-checks.yaml
git commit -m "$(cat <<'EOF'
test(runners): expect fixed gha-runners name without TF patch

EOF
)"
```

---

### Task 2: Values, ApplicationSet, Terraform — remove patch path

**Files:**
- Modify: `argocd/platform/gha-runner-scale-set/values.yaml`
- Modify: `argocd/bootstrap/applicationset.yaml`
- Modify: `terraform/gha-runners.tf`
- Delete: `scripts/patch-gha-runner-scale-set-name.sh`
- Possibly simplify: `scripts/check-features-overlays.sh` comment / `without_generators` strip of helm.parameters (keep strip harmless if block absent)
- Test: `bash scripts/check-gha-runners.sh`; `bash scripts/check-homepage-appset.sh`

**Interfaces:**
- Consumes: Task 1 CI contract
- Produces: live name from values only; TF = namespaces + Secret + NP

- [ ] **Step 1: Fix values name**

In `argocd/platform/gha-runner-scale-set/values.yaml`, replace header comments that mention UNSET / Terraform injection with: fixed GitHub name `gha-runners`; enable runners on one cluster at a time.

Set:

```yaml
runnerScaleSetName: gha-runners
```

- [ ] **Step 2: Clean ApplicationSet**

In `argocd/bootstrap/applicationset.yaml`:

1. Remove the entire `ignoreApplicationDifferences` block for `self-hosted-github-runners` / `.spec.sources[].helm.parameters` and its comment about Terraform / UNSET.
2. Remove the `{{- if eq .chart "gha-runner-scale-set" }}` `helm.parameters` / `runnerScaleSetName: gha-runners-UNSET` block.
3. Remove the `{{- if eq .name "self-hosted-github-runners" }}` `PruneLast=true` syncOption and its UNSET comment (only existed for patch/UNSET race).

- [ ] **Step 3: Slim `terraform/gha-runners.tf`**

Remove:

- `local.gha_runner_scale_set_name`
- `local.gha_runner_scale_set_patch_enabled`
- `kubernetes_config_map_v1.gha_runner_scale_set`
- `terraform_data.gha_runner_scale_set_helm_name`
- outputs `gha_runner_scale_set_name` and `gha_runner_scale_set_patch_enabled`

Keep file header comment updated: TF owns namespaces + PAT Secret + NP; Argo values fix `runnerScaleSetName: gha-runners`; no apply-time patch.

Ensure `kubernetes_secret_v1.gha_runner_github` no longer `depends_on` the deleted ConfigMap (only namespace).

- [ ] **Step 4: Delete the patch script**

```bash
rm scripts/patch-gha-runner-scale-set-name.sh
```

- [ ] **Step 5: Run checks — expect pass**

```bash
bash scripts/check-gha-runners.sh
bash scripts/check-homepage-appset.sh
```

Expected: both exit 0.

Also:

```bash
rg -n 'gha-runners-UNSET|patch-gha-runner-scale-set-name|gha_runner_scale_set_helm_name|gha_runner_scale_set_patch_enabled' \
  terraform/ argocd/ scripts/ .github/workflows/homepage-checks.yaml AGENTS.md examples/complete/
```

Expected: no hits in those paths (docs/ADR updated in Task 3).

- [ ] **Step 6: Commit** (only if user asked)

```bash
git add argocd/platform/gha-runner-scale-set/values.yaml \
  argocd/bootstrap/applicationset.yaml terraform/gha-runners.tf \
  scripts/patch-gha-runner-scale-set-name.sh
git commit -m "$(cat <<'EOF'
refactor(runners): fix scale-set name in values; drop TF patch

EOF
)"
```

---

### Task 3: ADR / AGENTS / README

**Files:**
- Modify: `docs/decisions/ADR-027-github-self-hosted-runners.md`
- Modify: `AGENTS.md` (runners bullet if it still says per-env / patch)
- Modify: `examples/complete/README.md` (patch / `-replace` / per-env name)
- Modify: `docs/superpowers/specs/2026-11-06-gha-runners-drop-name-patch-design.md` status → implemented
- Test: re-run `bash scripts/check-gha-runners.sh`; spot-check `rg 'gha-runners-UNSET|patch-gha-runner'` under `docs/decisions/ADR-027*` and `AGENTS.md`

**Interfaces:**
- Consumes: Task 2 behavior
- Produces: docs match fixed `gha-runners` + one-cluster rule

- [ ] **Step 1: Rewrite ADR-027 naming decision**

Replace Decision §2 / options table / consequences that describe:

- `gha-runners` / `gha-runners-<env>` via `var.env`
- `gha-runners-UNSET` + Terraform `helm.parameters` patch
- `-replace` of `terraform_data.gha_runner_scale_set_helm_name`
- `ignoreApplicationDifferences` / `PruneLast` for UNSET

With: **`runnerScaleSetName: gha-runners` in Git values**; ApplicationSet name stays `self-hosted-github-runners`; enable on one cluster at a time; destroy of that cluster’s ARS unregisters `gha-runners` only while no other cluster is registered under the same name.

Keep PAT / DinD / flag+overlay pattern.

- [ ] **Step 2: AGENTS.md + examples/complete README**

- Unique name → fixed `gha-runners` (one cluster at a time).
- Remove Secret precondition wording only if unchanged; remove any `local.ts_suffix` / patch / `-replace` instructions for the scale-set name.

- [ ] **Step 3: Final verify**

```bash
bash scripts/check-gha-runners.sh
rg -n 'gha-runners-UNSET|patch-gha-runner-scale-set-name|gha_runner_scale_set_helm_name' \
  AGENTS.md examples/complete/README.md docs/decisions/ADR-027-github-self-hosted-runners.md \
  terraform/gha-runners.tf argocd/ scripts/check-gha-runners.sh
```

Expected: check ok; no stale wiring (historical “rejected alternative” prose in ADR may mention old patch once as superseded — prefer deleting those operational runbook lines).

- [ ] **Step 4: Commit** (only if user asked)

```bash
git add docs/decisions/ADR-027-github-self-hosted-runners.md AGENTS.md \
  examples/complete/README.md \
  docs/superpowers/specs/2026-11-06-gha-runners-drop-name-patch-design.md \
  docs/superpowers/plans/2026-11-06-gha-runners-drop-name-patch-plan.md
git commit -m "$(cat <<'EOF'
docs(runners): ADR-027 fixed gha-runners name without TF patch

EOF
)"
```
