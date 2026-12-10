# Design: One shared `provision` recipe for `examples/complete` and `examples/onepassword`

- **Date:** 2026-11-15
- **Status:** approved; plan at docs/superpowers/plans/2026-11-15-shared-provision-recipe-plan.md
- **Related:** `examples/complete/justfile`, `examples/onepassword/`, root `justfile`, issue #109

## Problem

`examples/complete/justfile:93` defines a `provision` recipe that bootstraps the
local k3d cluster: kubeconfig check, `terraform init`, a state-guarded phased
Argo CD apply (root Application), Argo CD `/healthz` wait + login, wait for
`platform-pocket-id` Healthy, wait for Pocket ID MagicDNS, then a final apply.

`examples/onepassword` has no justfile at all, so there is no way to run the same
provision flow for it. The recipe cannot simply be `import`ed from
`complete/justfile` because `source_directory()` in that file always resolves to
`examples/complete` (`complete/justfile:7-10`), so it would apply the wrong
Terraform root.

## Goals

1. Define the `provision` logic **once** and use it from both `examples/complete`
   and `examples/onepassword`.
2. Keep `examples/complete` behavior byte-for-byte equivalent (same phased
   bootstrap, same waits).
3. Give `examples/onepassword` a real `provision` with no Argo CD phases.

## Non-goals

- Moving `k3d-up` / `k3d-down` / `k3d-status` / `k3d-env` / `destroy` /
  `mailpit-otp` out of `complete/justfile`. Only `provision` is shared.
- Changing the Argo CD / Pocket ID module defaults or the `terraform/` flags.
- Touching `examples/disaster-recovery/justfile` (stays independent).

## Anti-goals

- A shared recipe that silently applies the wrong `tf_dir` (the
  `source_directory()` trap).
- A parameterization so generic that neither caller is readable, or that needs a
  new `examples/`-level `variable` block (repo rule: ask first).
- Duplicating the phased bootstrap as a second copy in `onepassword/justfile`.

## Constraints

- Just variables in an imported file do not see the importer's variables, so the
  per-example paths (`tf_dir`, `secrets_file`) must be **recipe parameters**.
- Both examples sit two levels under the repo root, so a shared file placed at
  `examples/` can compute `repo_root` / `kubeconfig` itself.
- Preflight differs: `complete` needs `secrets.enc.yaml`; `onepassword` needs
  `OP_SERVICE_ACCOUNT_TOKEN` (or Connect vars) and has no secrets file.
- Root `justfile` imports `examples/complete/justfile`; `just provision` from
  the repo root must keep working.

## Approaches

- **A — Shared parameterized file (chosen).** New `examples/justfile.common`
  holds `provision tf_dir secrets_file argocd env`. Both examples import it;
  `complete/justfile` turns its `provision` into a call; `onepassword/justfile`
  (new) calls it with `argocd="false"`. Fixes the `source_directory()` trap by
  passing paths explicitly. No duplication, no cross-example path math.
- **B — Env-driven single import.** `onepassword/justfile` imports
  `complete/justfile` and overrides `tf_dir`/`secrets_file` via `env()`. Smallest
  new file, but `complete`’s recipe grows conditionals and `onepassword` inherits
  its Argo complexity. Rejected.
- **C — Extract only the non-Argo core.** Shared recipe does preflight/init/apply;
  `complete` keeps its bootstrap inline. Shares the core but leaves the Argo
  sequence one-example-only, so `provision` itself is not actually shared.
  Rejected (owner asked for one shareable `provision`).

## The how (decided)

`examples/justfile.common`:

```
provision tf_dir secrets_file="" argocd="false" env=environment
```

- Computes `repo_root` (parent of parent of its own dir) and
  `kubeconfig` (`env("K3D_KUBECONFIG", repo_root / "kubeconfig")`) itself.
- Preflight: any argument whose `<name>` ends in `_token` /
  `secrets_file` empty-vs-missing rules:
  - `secrets_file != ""` and missing → fail (complete).
  - `secrets_file == ""` → require `OP_SERVICE_ACCOUNT_TOKEN` or
    `OP_CONNECT_*` (onepassword).
- `kubectl get nodes` guard is implicit via the existing kubeconfig check, then
  `eval "$(just k3d-env)"` (resolved through the caller’s justfile).
- `terraform -chdir=<tf_dir> init -input=false`, then:
  - `argocd == "false"` → single `apply -auto-approve`.
  - `argocd == "true"` → the existing state-guarded phased sequence moved
    verbatim from `complete/justfile:100-183`.

Callers:

- `examples/complete/justfile` — `k3d-*`, `destroy`, `mailpit-otp` unchanged;
  `provision env=environment:` becomes
  `just --justfile <common> provision "examples/complete" <complete>/secrets.enc.yaml "true" {{env}}`.
- `examples/onepassword/justfile` (new) — top-level boilerplate + import +
  `provision` forwarding with `argocd="false"`.

## My calls (owner can override)

- Shared file named `examples/justfile.common`.
- `argocd` is an explicit parameter, not re-detected from Terraform state.
- `provision` passes `env` through explicitly rather than reading the ambient
  `ENV` inside the shared file.

## Verification

1. **Recipe wiring (offline).** `just --list` from the repo root still shows
   `provision`; `just --justfile examples/onepassword/justfile --list` shows it
   too; `just --summary` shows no duplicate `provision`.
2. **Parity (no cluster writes).** `terraform -chdir=examples/complete plan`
   before vs. after the refactor is identical for the same inputs; diff the
   extracted bootstrap body against `complete/justfile:100-183` to confirm it
   moved verbatim.
3. **Live k3d — `examples/complete` (unchanged path).** `just k3d-up` →
   `eval "$(just k3d-env)"` → `just provision`; confirm Argo CD `/healthz`,
   `platform-pocket-id` Healthy, Pocket ID MagicDNS `HTTP 200/302`, and
   `kubectl -n argocd get applications` Synced/Healthy (ADR-006 Layer 3).
4. **Live k3d — `examples/onepassword` (new path).** With
   `OP_SERVICE_ACCOUNT_TOKEN`, `kubectl get nodes` Ready, and the vault/item
   fields present: `just --justfile examples/onepassword/justfile provision`
   runs `init` + a single `apply -auto-approve` with no Argo phases, and the
   minimal resources land (e.g. `kubectl get ns`).
5. **Failure paths.** `secrets_file` missing → non-zero with the existing
   message; empty `OP_SERVICE_ACCOUNT_TOKEN` → non-zero before any `init`.
6. **Docs.** `examples/onepassword/README.md` describes how to run
   `just provision`; record commands + outcome in the PR per AGENTS (no
   secrets/OTP/age keys committed).

## Left to the builder

- Exact `just --justfile` recursion vs. recipe-in-same-file mechanics; whether
  `k3d-env` should also move into common so the shared recipe can call it with a
  single `just` invocation.
- Whether the missing-`OP_SERVICE_ACCOUNT_TOKEN` preflight belongs in the
  recipe or stays documented in the README.
- README updates for `examples/onepassword` (how to run `just provision`).

## Revision 2026-11-15 (owner)

Owner: the Terraform flow must be identical to `examples/complete`, so the
recipe no longer branches. Supersedes the `argocd` parameter above:

- `examples/justfile.common` `provision tf_dir secrets_file="" env=environment`
  **always** runs the phased Argo CD / Pocket ID bootstrap. The single-apply
  `argocd="false"` path is gone.
- Both wrappers drop the `argocd` argument.
- `examples/onepassword` mirrors `examples/complete`'s inputs (minimum set):
  `argocd_enabled = true`, `argocd_ui_enabled = true`,
  `argocd_features_profile = "k3d"`, `argocd_github_token`,
  `tailscale_operator_enabled = true`, `argocd_root_app_enabled`,
  `pocketid_oidc_enabled`, `coder_enabled`.
- `examples/onepassword/variables.tf` gains `argocd_root_app_enabled` (`true`),
  `pocketid_oidc_enabled` (`true`), `coder_enabled` (`false`) — the phased
  recipe passes `-var` for them, and Terraform errors on undeclared variables.
- `argocd_github_token` is a new **field in the same `terraform` 1Password
  item** (owner choice).
- Not included (follow-up): `sops_secrets_operator_enabled`, Coder/Backstage/
  OneTimeSecret/Hermes inputs. Risk: the Argo `k3d` profile apps that need
  SopsSecrets may not become Healthy until the sops operator is enabled.

## Revision 2 — 2026-11-15 (owner)

- Recipe signature is now `provision tf_dir secrets_file="" env=""`: `env` is
  optional. When it is empty the recipe does **not** inject `-var=env=...`, so
  the example's own `env` default wins (its `variables.tf`/tfvars).
- `examples/onepassword` sets `env` default `1password-example` in
  `variables.tf` and its `terraform.tfvars` is removed (single source). The
  wrapper passes no `env`, so `just provision` yields `argocd-1password-example.*`.
- `examples/complete` still forwards `env=$HOSTNAME` (`environment`), unchanged.
- `examples/justfile.common` no longer computes `environment` (moved out).
