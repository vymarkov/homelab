# Cursor agent pod name includes `env`

## Goal

Give each Cursor My Machines worker a pod name that includes Terraform `var.env`, including when `env` is `prod`, so two clusters that share one Cursor API key do not register the same machine.

## Naming

The StatefulSet name is `cursor-agent-${var.env}`. Kubernetes names each pod `<statefulset>-<ordinal>`.

| `env` | StatefulSet | Pod (ordinal 0) | Cursor machine name |
| --- | --- | --- | --- |
| `prod` | `cursor-agent-prod` | `cursor-agent-prod-0` | `homelab-cursor-agent-prod-0` |
| `sandbox` | `cursor-agent-sandbox` | `cursor-agent-sandbox-0` | `homelab-cursor-agent-sandbox-0` |

`start.sh` already sets `WORKER_NAME` to `homelab-${HOSTNAME}`. `HOSTNAME` is the pod name, so the script stays unchanged.

`output.machine_names` already formats `homelab-${local.sts_name}-${i}`. After `local.sts_name` includes `env`, that output matches the registered name. No output formula change.

The HPA metadata name uses `local.sts_name`, so it becomes `cursor-agent-${env}` as well.

## Wiring

Add `variable "env"` (string, required) to `terraform/modules/cursor-self-hosted-agents`.

Pass `env = var.env` from `terraform/cursor-self-hosted-agents.tf`.

`terraform-dev/main.tf` and `terraform-dr/main.tf` already pass `env` into the root module. They do not gain a new variable.

Set `local.sts_name` to `"cursor-agent-${var.env}"`.

## Validation

When the worker StatefulSet is deployed (`local.deploy` is true), the plan fails if any of these is false. Do not truncate or rewrite `env`.

1. `var.config.replicas_max >= 1`, so the highest ordinal `replicas_max - 1` is not negative. This is the bound ADR-010 already requires at deploy time. It is not implemented in the module today. Enforce it in this same precondition so the pod-name length check has a defined ordinal. Do not add a separate replica-bounds feature.
2. `var.env` itself is a non-empty DNS label: lowercase letters, digits, and hyphens, starting and ending with a letter or digit (`^[a-z0-9]([a-z0-9-]*[a-z0-9])?$`). An empty `env` must fail. A check of only the composed pod name would allow `cursor-agent--0`.
3. The pod name for that highest ordinal, `cursor-agent-${var.env}-${replicas_max - 1}`, is at most 63 characters. A `var.env` that already passes rule 2 makes this composed name a legal DNS label whenever it fits in 63 characters, so the length check is the only extra rule.

`cursor-agent-` is 13 characters and `-<ordinal>` is at least 2 (`-0`). With `replicas_max = 1` the budget for `env` is 48 characters. A longer ordinal (for example `10`) shortens that budget. The StatefulSet name is a shorter prefix of that pod name, so it does not need a second check.

Put the check in a `lifecycle` precondition on `kubernetes_stateful_set_v1.cursor_agent`. A `count = 0` resource is not evaluated, so a bad `env` does not fail plans that leave workers undeployed.

## Replacement

The first apply with a new `env` replaces StatefulSet `cursor-agent` with `cursor-agent-<env>`. The selector label `app` changes with the set name, and StatefulSet selectors are immutable, so this is a destroy and create.

The volume claim template stays named `workspace`. The new PVC is `workspace-cursor-agent-<env>-0`. The previous PVC `workspace-cursor-agent-0` is retained by the StatefulSet and is not mounted. This change does not delete it.

## Unchanged

- Namespace `cursor-agents` (still `var.config.namespace`).
- Secret names `cursor-credentials` and `ghcr-pull-secret`.
- ConfigMap name `cursor-start-script`.
- `start.sh`, including the `homelab-${HOSTNAME}` default.
- The `machine_names` expression, other than the value of `local.sts_name`.

## Docs

Amend ADR-010 decision 7 (identity `--name "homelab-${HOSTNAME}"` and the StatefulSet hostname) and the implementation note that repeats `machine name homelab-${HOSTNAME}` so both state:

- StatefulSet name is `cursor-agent-${env}` for every `env`, including `prod`.
- Pod name is `cursor-agent-${env}-<ordinal>`.
- Registered name remains `homelab-${HOSTNAME}`.
- Replacing the set creates a new PVC and leaves the previous `workspace-cursor-agent-*` claim in the namespace.

Document the module input `env` and the resulting pod name in `terraform/modules/cursor-self-hosted-agents/README.md`.

## Checks

This module has no Terraform test file. Verify with:

```bash
terraform fmt -check terraform/cursor-self-hosted-agents.tf terraform/modules/cursor-self-hosted-agents
terraform -chdir=terraform validate
```

Run both inside devbox. Expect `validate` to succeed. A live apply is not part of this change.

## Out of scope

- Setting `env` in gitignored `terraform-dev/terraform.tfvars` (operator step on each machine).
- Renaming the namespace.
- Deleting orphaned PVCs.
- Changing `start.sh`.
- Adding a Terraform test harness for this module.
