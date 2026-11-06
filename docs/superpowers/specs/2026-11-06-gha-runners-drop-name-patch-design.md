# Design: drop Terraform runnerScaleSetName patch; fixed `gha-runners`

- **Date:** 2026-11-06
- **Status:** implemented; plan at `docs/superpowers/plans/2026-11-06-gha-runners-drop-name-patch-plan.md`
- **Related:** ADR-027 (self-hosted GitHub Actions runners)
- **Process:** superpowers `brainstorming` → this spec → `writing-plans`
- **Supersedes (naming injection only):** fail-closed `gha-runners-UNSET` +
  `scripts/patch-gha-runner-scale-set-name.sh` +
  `terraform_data.gha_runner_scale_set_helm_name` from ADR-027 Decision §2

## 1. Goal

Remove the apply-time kubectl/`local-exec` patch that injects
`runnerScaleSetName` into the Argo Application. Use one fixed GitHub scale-set
name everywhere: **`gha-runners`**, set in the Argo Helm values file.

Operational rule (accepted): only one cluster has runners enabled at a time so
they do not fight over the same GitHub registration.

## 2. Current state

| Piece | Role |
| --- | --- |
| `argocd/platform/gha-runner-scale-set/values.yaml` | `runnerScaleSetName: gha-runners-UNSET` |
| ApplicationSet | `helm.parameters` default `gha-runners-UNSET`; `ignoreApplicationDifferences` on parameters |
| `terraform/gha-runners.tf` | `local.gha_runner_scale_set_name` from `var.env`; ConfigMap; `terraform_data` + `patch-gha-runner-scale-set-name.sh` |
| Official chart | Reads **Helm value** `runnerScaleSetName` only — not a ConfigMap |

The patch fails when the Application is missing (e.g. overlay off / Argo not
synced yet) after a 180s wait — the failure mode that motivated this change.

## 3. Decisions

1. **Shared name `gha-runners`** on every cluster (not per-`env`).
2. **Fail-closed UNSET + TF patch removed** — name lives in Git values.
3. **ConfigMap is not a viable injection path** for the official chart (no API
   to read scale-set name from a ConfigMap; would need more glue than the patch).
4. **Collision risk accepted:** enable runners on one cluster only.

## 4. Changes

### 4.1 Argo values / ApplicationSet

- Set `runnerScaleSetName: gha-runners` in
  `argocd/platform/gha-runner-scale-set/values.yaml`.
- Remove AppSet `helm.parameters` block for `runnerScaleSetName` and the
  `gha-runners-UNSET` default.
- Remove `ignoreApplicationDifferences` on `.spec.sources[].helm.parameters`
  for `self-hosted-github-runners` if it exists only for this patch.
- Drop comments that describe Terraform name injection / UNSET.

### 4.2 Terraform

In `terraform/gha-runners.tf` (and any outputs / docs that reference them):

- Delete `terraform_data.gha_runner_scale_set_helm_name` and
  `local.gha_runner_scale_set_patch_enabled`.
- Delete `kubernetes_config_map_v1.gha_runner_scale_set`.
- Delete `local.gha_runner_scale_set_name` (or replace any remaining
  references with the constant `"gha-runners"` only if an output stays useful;
  prefer removing the output if unused).
- Keep: namespaces, PSA, `Secret/gha-runner-github`, NetworkPolicies,
  `github_actions_runners_enabled`, overlay-vs-flag check.

Delete `scripts/patch-gha-runner-scale-set-name.sh`.

### 4.3 CI / checks

Update `scripts/check-gha-runners.sh` (and homepage-checks workflow greps if
any) to:

- Require `runnerScaleSetName: gha-runners` in values (not UNSET).
- Stop requiring the patch script / `terraform_data` / `gha_runner_scale_set_patch_enabled`.
- Keep chart / DinD / Secret / overlay asserts that still apply.

### 4.4 Docs

Update ADR-027 Decision §2 (scale-set name), consequences, tickets, AGENTS.md,
`examples/complete/README.md`, and Argo comments: fixed `gha-runners`; no
patch; one-cluster-at-a-time rule.

## 5. Unchanged

- Argo ownership of ARC charts; TF ownership of namespaces + PAT Secret
- Chart version, DinD template, `minRunners` / `maxRunners`
- Overlay-only-`enabled` rule (ADR-026)
- Workflow / `RUNNER_LABEL` ticket content except the label string is always
  `gha-runners` when self-hosted

## 6. Migration

- Clusters already patched to `gha-runners`: sync keeps the same GitHub name.
- Clusters registered as `gha-runners-<env>`: after sync, GitHub shows
  `gha-runners`; update `vars.RUNNER_LABEL` / hard-coded `runs-on`.
- After apply, no `-replace` of `terraform_data.gha_runner_scale_set_helm_name`.

## 7. Verification

- `bash scripts/check-gha-runners.sh` passes.
- `helm template` of the scale-set values renders AutoscalingRunnerSet /
  related objects named for `gha-runners` (not UNSET / release name alone).
- `terraform plan` with runners enabled does not create
  `terraform_data.gha_runner_scale_set_helm_name`.

## 8. Out of scope

- Reintroducing per-cluster unique names (AppSet matrix, ConfigMap glue, etc.)
- Enabling runners on prod (separate ops change: TF flag + `features.prod.yaml`)
- Workflow migration ticket beyond documenting the fixed label
