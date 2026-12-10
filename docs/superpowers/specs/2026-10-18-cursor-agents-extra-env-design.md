# Design: Cursor self-hosted agents `extra_env` secrets map

Date: 2026-10-18  
Status: approved for implementation planning  
Related: [ADR-010](../../decisions/ADR-010-cursor-my-machines-dind.md)

## Goal

Let operators inject additional secrets into Cursor My Machines worker pods as
environment variables, via a map on the module `config` object, without changing
the required Cursor API key / GitHub PAT / username inputs.

## Decisions (from brainstorming)

| Topic | Choice |
| --- | --- |
| Scope of map | **Additive** — keep `cursor_api_key`, `github_pat`, `github_username`; extras are separate |
| Injection | Dedicated Secret `cursor-extra-env` + container `envFrom.secretRef` |
| API shape | Nest as `config.extra_env` (`optional(map(string), {})`) |
| Key collisions | Allowed; document last-wins; no Terraform validation |
| Restart on map change | **Default on** via pod-template checksum annotation; opt-out with `config.extra_env_restart_on_change` |
| Built-in env injection | Unchanged (still plaintext `env.value` for `CURSOR_API_KEY` / `GIT_PAT`) — out of scope |

## Architecture

```
config.extra_env (map) ──► kubernetes_secret_v1.cursor_extra_env
                              │
                              └── envFrom.secretRef ──► cursor-agent container
config.extra_env_restart_on_change ──► optional pod annotation hash ──► StatefulSet rollout
```

### Module inputs

Extend `variable "config"` in
`terraform/modules/cursor-self-hosted-agents/variables.tf`:

| Field | Type | Default | Meaning |
| --- | --- | --- | --- |
| `extra_env` | `optional(map(string), {})` | `{}` | Env name → secret value |
| `extra_env_restart_on_change` | `optional(bool, true)` | `true` | When true, annotate pod template with a hash of `extra_env` so map edits roll the StatefulSet |

Deploy gate unchanged: `enabled` + non-empty `cursor_api_key` + `github_pat` +
`github_username`.

### Resources

When `local.deploy` is true **and** `length(var.config.extra_env) > 0`:

1. Create `kubernetes_secret_v1.cursor_extra_env` named `cursor-extra-env` in the
   worker namespace; `data` = the map (provider base64-encodes).
2. On the worker container, add a `dynamic "env_from"` block referencing that
   Secret.

When the map is empty: do not create the Secret; do not attach `envFrom`.

Existing resources (`cursor-credentials`, GHCR pull secret, start ConfigMap,
StatefulSet, HPA) keep current behavior for required secrets.

### Restart behavior

| Change | Restarts? |
| --- | --- |
| `{}` → non-empty or reverse | Yes — `envFrom` appears/disappears on the template |
| Key/value edits while map stays non-empty, `extra_env_restart_on_change = true` | Yes — checksum annotation on the pod template changes |
| Same edits, `extra_env_restart_on_change = false` | No — Secret updates in place; operator restarts manually |
| Built-in API key / PAT TF changes | Unchanged (template `env.value` already diffs) |

Checksum annotation key: `cursor.homelab/extra-env-hash`. Value:
`sha256(jsonencode(var.config.extra_env))` (Terraform `jsonencode` sorts object
keys, so map order does not churn). Set the annotation only when
`extra_env_restart_on_change` is true **and** the map is non-empty. When
`extra_env_restart_on_change` is false or the map is empty, omit the annotation so
Secret-only updates (or no Secret) do not roll pods via the hash.

Toggling `extra_env_restart_on_change` from false → true may roll once when the annotation
appears; document that.

### Root wiring

- Add the same optional fields to root `cursor_self_hosted_agents_config` in
  `terraform/variables.tf`.
- Pass through `terraform/cursor-self-hosted-agents.tf`.
- Wire through `examples/complete/` and `examples/disaster-recovery/` module call sites so the
  type stays compatible (default `{}` / `true` keeps existing callers working).

**Sensitivity:** nesting secrets in `config` makes the whole object sensitive in
Terraform plans/state. Acceptable for this design; document in the module README.

### Collision policy

Operators must not put `CURSOR_API_KEY`, `GIT_PAT`, `HOME`, or `WORKER_DIR` in
`extra_env` if they want built-in behavior preserved. No plan-time reject; Kubernetes
env merge / last-wins applies.

## Out of scope

- Migrating built-in `CURSOR_API_KEY` / `GIT_PAT` to `secretKeyRef`
- ADR-005 in-cluster `SopsSecret` for worker extras
- Team Pools / Enterprise workers
- Validating env var name syntax beyond what the Kubernetes API rejects

## Docs & verification

- Update `terraform/modules/cursor-self-hosted-agents/README.md` (`extra_env`,
  Secret name, `envFrom`, collision warning, restart knob, sensitivity note).
- Optional one-line ADR-010 Consequences amend.
- `terraform fmt` / `validate` on `terraform/` (and module).
- Plan check: empty map vs non-empty shows Secret + annotation; flip
  `extra_env_restart_on_change` shows annotation presence/absence.

## Acceptance

1. With deploy gate true and `extra_env = { "FOO" = "bar" }`, Secret
   `cursor-extra-env` exists and the worker container has `envFrom` to it; `FOO`
   is visible in a new/restarted pod.
2. Clearing `extra_env` to `{}` removes the Secret and `envFrom`.
3. Changing a map value with default `extra_env_restart_on_change = true` changes the pod
   template annotation and triggers a StatefulSet rollout in plan.
4. With `extra_env_restart_on_change = false`, the same value change updates only the
   Secret in plan (no template annotation churn).
5. Existing deploy without `extra_env` continues to work (defaults).
