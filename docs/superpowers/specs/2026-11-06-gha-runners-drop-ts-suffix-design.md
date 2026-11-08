# Design: drop `ts_suffix` from GitHub Actions runner scale-set naming

- **Date:** 2026-11-06
- **Status:** implemented on `feat/runners-adr-027`
- **Branch:** `feat/runners-adr-027`
- **Related:** ADR-027 (self-hosted GitHub Actions runners)
- **Process:** superpowers `brainstorming` → this spec → `writing-plans`

## 1. Goal

Stop deriving the ARC / GitHub scale-set name from `local.ts_suffix`. Keep the same
per-cluster names (`gha-runners` on prod, `gha-runners-<env>` otherwise), keyed only
off `var.env` in `terraform/gha-runners.tf`. MagicDNS Tailscale hosts continue to use
`local.ts_suffix` unchanged.

## 2. Current state

| Piece | Behavior |
| --- | --- |
| `terraform/locals.tf` | `ts_suffix = var.env == "prod" ? "" : "-${var.env}"` (MagicDNS + homepage hrefs) |
| `terraform/gha-runners.tf` | `gha_runner_scale_set_name = "gha-runners${local.ts_suffix}"` |
| Git / AppSet default | `runnerScaleSetName: gha-runners-UNSET` (fail-closed placeholder) |
| Terraform patch | `terraform_data.gha_runner_scale_set_helm_name` sets Helm parameter to the local name |
| Docs / comments | ADR-027, AGENTS.md, values/features/AppSet comments equate uniqueness with `ts_suffix` |
| CI | `scripts/check-gha-runners.sh` greps for the old assignment string |

Live GitHub names for a given `env` already match the intended post-change strings.

## 3. Decision

**Chosen:** ternary on `var.env` in `gha-runners.tf` only:

```hcl
gha_runner_scale_set_name = var.env == "prod" ? "gha-runners" : "gha-runners-${var.env}"
```

Rejected alternatives (chat):

- Shared name `gha-runners` everywhere (lose multi-cluster uniqueness)
- Explicit `gha_runner_scale_set_name` variable (more knobs than needed)
- Always `gha-runners-${var.env}` including prod (name churn)
- Rename-only local (`gha_runner_env_suffix`) — still a suffix concept

## 4. Changes

### 4.1 Terraform

In `terraform/gha-runners.tf`:

- Replace the `local.ts_suffix` interpolation with the ternary above
- Update file/header comments, precondition `error_message`s, and
  `output "gha_runner_scale_set_name"` description to describe `var.env`, not `ts_suffix`

No other Terraform files. Do not edit `local.ts_suffix` in `locals.tf`.

### 4.2 Checks

In `scripts/check-gha-runners.sh`:

- Replace the grep that requires
  `gha_runner_scale_set_name = "gha-runners${local.ts_suffix}"`
  with a check for the new ternary assignment (exact string match, same style as today)

### 4.3 Docs and comments

Retarget wording from `gha-runners${ts_suffix}` / “same as Tailscale `ts_suffix`” to
“`gha-runners` when `env=prod`, else `gha-runners-<env>` via `var.env`”:

- `docs/decisions/ADR-027-github-self-hosted-runners.md`
- `AGENTS.md` (runners secret bullet)
- `examples/complete/README.md` (runners row)
- Comments in `argocd/platform/gha-runner-scale-set/values.yaml`,
  `argocd/config/features.yaml`, `argocd/bootstrap/applicationset.yaml`

Do not rewrite historical MagicDNS ADRs or other apps’ `ts_suffix` usage.

## 5. Unchanged

- Fail-closed `gha-runners-UNSET` git default and Terraform name patch
- Secret / namespaces / NetworkPolicies / PSA
- Workflow / `vars.RUNNER_LABEL` ticket (still one label string equal to the cluster’s scale-set name)
- Two clusters with the same `env` still share one GitHub name (document as same-`env` collision, not same-`ts_suffix`)

## 6. Verification

- `scripts/check-gha-runners.sh` (and existing CI that runs it)
- Optional: `terraform validate` / plan under `examples/complete` if a kubecontext is available
- No expected live name change for a given `env`; no required GitHub re-registration

## 7. Out of scope

- Removing or changing `local.ts_suffix` for Tailscale / Homepage / OIDC hosts
- Changing prod `runs-on` from `gha-runners` to `gha-runners-prod`
- Workflow migration ticket / `RUNNER_LABEL` rollout
