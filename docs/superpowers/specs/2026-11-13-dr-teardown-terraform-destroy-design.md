# DR harness: terraform destroy before k3d delete (Tailscale cleanup)

**Date:** 2026-11-13  
**Status:** Approved  
**Scope:** `examples/disaster-recovery/` justfile + scripts (if needed),
`.github/workflows/dr-test.yaml`, isolation tests, short README note

## Goal

Always run **Terraform destroy** for both DR workspaces (`source`,
`recovery`) **while the k3d API and Tailscale operator are still up**, then
delete the k3d clusters. That lets the operator delete Ingress proxy devices
from the tailnet and free MagicDNS names such as `pocket-id-k3ddr`.

## Non-goals

- Making Tailscale operator / proxy devices **ephemeral** (stock operator has
  no chart/`ProxyClass` flag; PR #15508 closed; ADR-021 F11)
- Deleting remote machines via **`tailscale` CLI** (CLI only affects the local
  node; remote remove is admin console or API)
- **API** `DELETE /api/v2/device/{id}` fallback for operator or stuck proxies
  (follow-up)
- Unique `env` / hostname per CI `run_id` (separate fix if needed)
- Teardown inside `ci-e2e` itself (stays workflow `if: always()` + explicit
  just recipes)

## Context

Today CI teardown is hard delete only:

```yaml
if: always()
k3d cluster delete "$DR_SOURCE_CLUSTER" || true
k3d cluster delete "$DR_RECOVERY_CLUSTER" || true
```

Hard delete orphans Tailscale Ingress proxies and the operator device because
nothing runs operator `Cleanup` → `Devices().Delete`.

While the operator is running, deleting the Kubernetes Ingress (as part of
`terraform apply -destroy`) **does** remove those proxy devices. The
operator’s own device (`tailscale-operator-<env>`) is **not** removed by that
path; v1 accepts that orphan.

`examples/disaster-recovery/tests/isolation.sh` currently **forbids**
`destroy` / `k3d-down` recipes. That guard must flip to **require** destroy
recipes and CI order.

Reference pattern: `examples/complete/justfile` `destroy` →
`terraform apply -destroy` then `k3d-down`.

## Decisions

1. **Approach:** just recipes `destroy-source` / `destroy-recovery` and a thin
   `destroy-all` (recovery then source), called from CI `always()` **before**
   `k3d cluster delete`. Same path locally. CI may call `destroy-all` or the
   two recipes; both must exist.
2. **Auth for destroy:** same secrets as provision (`secrets.enc.yaml` +
   `SOPS_AGE_KEY` / `gen-env.sh`). No new Tailscale API credential in v1.
3. **Operator orphan:** accepted for v1; API cleanup is a documented
   follow-up.
4. **Soft failure:** if kubeconfig missing or API dead, skip destroy with a
   warning and continue to hard delete. CI wraps destroy with `|| true` so
   teardown never blocks Docker/k3d cleanup.

## Teardown order

Per workspace (both must run; preferred order **recovery then source**):

1. Confirm kubeconfig exists and `kubectl get nodes` succeeds; else soft skip.
2. `terraform init` + `workspace select` (`source` | `recovery`).
3. `terraform apply -destroy -auto-approve` (mirror `examples/complete`).
4. After both destroys (or skips): `k3d cluster delete` for both clusters.
5. Existing: Garage compose `down -v`, remove kubeconfig files.

CI `always()` step becomes:

```text
just destroy-recovery || true
just destroy-source || true
k3d cluster delete … || true
compose down …
rm kubeconfigs
```

`ci-e2e` does **not** call destroy.

## Components

| Piece | Change |
|-------|--------|
| `examples/disaster-recovery/justfile` | Add `destroy-source`, `destroy-recovery`, `destroy-all`; update header comment that forbade teardown |
| `scripts/` | Optional shared `destroy.sh <workspace>` if logic is non-trivial; otherwise inline in just (as complete) |
| `.github/workflows/dr-test.yaml` | Call destroy recipes before `k3d cluster delete` |
| `tests/isolation.sh` | Require destroy recipes; assert CI calls them before `k3d cluster delete`; drop ban on destroy recipes |
| `examples/disaster-recovery/README.md` | Short note: why destroy before delete; operator orphan OK |

## Error handling

| Situation | Behavior |
|-----------|----------|
| Cluster already gone | Soft skip destroy; hard delete / compose continue |
| Destroy partial fail (timeout, finalizer) | Log; CI continues to `k3d delete`. Possible leftover MagicDNS / operator device — accepted for v1 |
| Missing secrets / `SOPS_AGE_KEY` on teardown | Destroy fails soft (`\|\| true`); hard delete as today |

## Testing

- Isolation: recipes exist; workflow `always()` invokes destroy **before**
  `k3d cluster delete`; `ci-e2e` still must not embed teardown.
- Live/CI: after a successful destroy path, Ingress hostnames for the DR env
  suffix should no longer occupy MagicDNS (manual check OK for v1). Operator
  device may remain.
- No automated Tailscale CLI assert in CI.

## Acceptance

1. CI `always()` always attempts TF destroy for both workspaces before
   `k3d cluster delete`.
2. Local `just destroy-source` / `destroy-recovery` work without editing the
   workflow.
3. Isolation tests pass with the new asserts.
4. Docs state: operator orphan OK; ephemeral / API cleanup are follow-ups.

## Follow-ups (out of this change)

- Tailscale API device delete for operator + stuck proxies (needs
  `devices:core` OAuth/API key policy).
- Revisit ephemeral if Tailscale ships #21341 / operator ephemeral support.
- Per-run unique `env` if parallel CI still clashes on names.
