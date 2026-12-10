# Homepage MCP component (ADR-050, Decision C2) — design

Date: 2026-12-10. Status: **planned** (owner go "Proceed ADR-050",
2026-12-10). Implements Decision item 1–2 of
[ADR-050](../../decisions/ADR-050-homepage-mcp-consumer-opt-in.md) (accepted,
merge `5d57721`). Plan:
[2026-12-10-homepage-mcp-component.md](../plans/2026-12-10-homepage-mcp-component.md).

## Intent

Ship an off-by-default kustomize Component that turns on Homepage's built-in
MCP server (`/api/mcp`, read-only) for a consumer that includes it. A
consumer that does nothing gets byte-identical manifests. The prod consumer
(`homelab-infra`) opts in later on its own; this repository turns nothing on.

## Goals

- `argocd/apps/homepage/components/mcp/` (`kind: Component`) patches
  Deployment `homepage` with:
  - env `HOMEPAGE_MCP_ENABLED="true"`;
  - env `HOMEPAGE_MCP_TOKEN` from `secretKeyRef` Secret `homepage-mcp`, key
    `HOMEPAGE_MCP_TOKEN`, **not** optional;
  - `secret.reloader.stakater.com/reload: "homepage-auth,homepage-oidc,homepage-mcp"`
    and `configmap.reloader.stakater.com/reload: "homepage,homepage-public"`.
- The base `kustomization.yaml` does not list the component; `kustomize
  build argocd/apps/homepage` is byte-identical to `master`.
- `scripts/check-homepage-manifests.sh` (run by `homepage-checks.yaml`)
  builds the base alone and the base with the component and fails if the
  component drifts from the contract or from what the pod reads.
- Proof on the reused k3d sandbox through the real consumer path: an
  `app-homepage` source override to a kustomize overlay that uses this repo's
  base and component as **remote** URLs (ADR test plan steps 1–7).
- A consumer rollout plan `docs/rollouts/ADR-050-homepage-mcp.md`
  (`writing-an-adr` §5) in the same PR, written after the proof.

## Non-goals

- The base ADR-015 annotation gap (Decision item 3): a separate PR. This PR
  does not edit `argocd/apps/homepage/deployment.yaml` nor the base
  annotation assertion in the check script.
- Any Secret or token: no `homepage-mcp` SopsSecret, example, or value in
  this repo's mainline (ADR-005, ADR-034). The sandbox token lives only on a
  throwaway test branch, SOPS-encrypted, deleted after the proof.
- `HOMEPAGE_MCP_ALLOW_WRITE` (Decision item 2: read-only, forbidden).
- Database, new Ingress, OIDC / Pocket ID changes, image bump, Reloader
  namespace changes, Terraform changes, features rows.
- The `homelab-infra` rollout itself and ADR-047 (LiteLLM).

## Interface (public contract of the module)

| Item | Value | Change = |
| --- | --- | --- |
| Component path | `argocd/apps/homepage/components/mcp` | breaking |
| Secret name | `homepage-mcp` (namespace `homepage`) | breaking |
| Secret key | `HOMEPAGE_MCP_TOKEN` (≥ 32 chars, consumer-owned) | breaking |
| Consumer usage | `components: [https://github.com/vymarkov/k8s-homelab//argocd/apps/homepage/components/mcp?ref=<same ref as the base>]` | — |

The component owns the **full** Reloader lists because a strategic-merge
patch replaces the annotation value. When the base starts reading another
Secret or ConfigMap, the check fails until the component list is updated in
the same PR.

## Design

### Files

```
argocd/apps/homepage/components/mcp/
  kustomization.yaml     # apiVersion kustomize.config.k8s.io/v1alpha1, kind Component,
                         # patches: deployment-patch.yaml → Deployment homepage;
                         # header comment: contract + consumer usage + read-only rule
  deployment-patch.yaml  # strategic-merge patch (annotations + 2 env entries)
```

Content is the one proven in the ADR's acceptance run on
`origin/test/adr-050-remote` (same two files), plus the header comment.

Argo CD: `app-homepage` is a `directory` row without an explicit
`directory:` block, so Argo builds `argocd/apps/homepage` with kustomize
(the base `kustomization.yaml` exists for that). A Component that the base
does not list is never rendered, so the live sandbox and prod do not change.

### Check script

`scripts/check-homepage-manifests.sh` today fails on **any** nested YAML
under `argocd/apps/homepage` ("directory.recurse is false"). It changes to:

1. Nested-YAML guard: the only allowed nested files are
   `components/mcp/kustomization.yaml` and `components/mcp/deployment-patch.yaml`.
2. Base `kustomization.yaml` has no `components:` key and does not mention
   `components/`.
3. `kustomize build` of the base: no `HOMEPAGE_MCP` string anywhere.
4. `kustomize build` of a temp overlay (base + component):
   - `HOMEPAGE_MCP_ENABLED` value `"true"`; `HOMEPAGE_MCP_TOKEN` from
     `secretKeyRef` `homepage-mcp` / `HOMEPAGE_MCP_TOKEN`, `optional` absent
     or `false`; no `HOMEPAGE_MCP_ALLOW_WRITE`; no other `HOMEPAGE_MCP_*`.
   - no object named `homepage-mcp` (no Secret or SopsSecret shipped);
     same object count as the base.
   - Reloader coverage (ADR-015): the comma list in
     `secret.reloader.stakater.com/reload` equals, as a sorted set, every
     Secret the rendered pod reads (`secretKeyRef`, `envFrom.secretRef`,
     `volumes[].secret`, projected); same for ConfigMaps
     (`configMapKeyRef`, `envFrom.configMapRef`, `volumes[].configMap`,
     projected).
   - Isolation: the composed output with the Deployment's annotations reset
     to the base's and the `HOMEPAGE_MCP_*` env entries deleted is
     byte-identical to the base output (the component touches nothing else).
     Reading the base annotations from the base build keeps this valid after
     the item-3 PR.

`homepage-checks.yaml` already installs kustomize v5.7.0 (the version the
ADR recorded in Argo CD's repo-server) and runs this script; no workflow
change. Byte-identity of the base against `master` is a one-off check in the
plan and PR evidence (the base files are untouched in this PR).

### Sandbox proof shape

The sandbox's `app-homepage` already exists in namespace `homepage`, which
Reloader watches. A second Application on the same Deployment would fight
it, and a new namespace is not watched by Reloader. So the proof uses the
module's own consumer mechanism: a gitignored
`examples/complete/*_override.tf` sets `module "k8s"`
`argocd_app_source_overrides["app-homepage"]` to a test overlay on a
throwaway branch. The overlay is what `homelab-infra` will have: remote base
and remote component URLs, a SopsSecret `homepage-mcp` with a throwaway
token, a ConfigMap patch. Removing the override is the rollback drill.

## Risks

| Risk | Mitigation |
| --- | --- |
| Repo is private; Argo repo-server cannot fetch the remote base/component | Sandbox root already reads the repo; ADR step 1 passed on 104 the same way. If `repository not found`: stop, report, no new credential without the owner |
| `homepage-oidc` missing → every `/api/mcp` request 500 (ADR Consequences) | Preflight checks both keys exist on the sandbox; stop otherwise |
| Port-forward Host `localhost:3000` is not in `HOMEPAGE_ALLOWED_HOSTS` → 400 | Positive calls send `Host: <HOMEPAGE_ALLOWED_HOST>` from ConfigMap `homepage-public`; the default Host is the "wrong Host" case |
| Override file wins over another `*_override.tf` / plan touches more than root | `testing-app-changes` step 4 grep; plan must be `1 to change` (root) only |
| Throwaway token leaks | Generated into a shell variable / file in scratch, never printed; encrypted before commit; test branch deleted after proof |

## Acceptance

See the plan's "Acceptance criteria"; in short: static checks green, base
byte-identical to `master`, ADR test plan steps 1–7 PASS on
`homelab-sandbox-105` with evidence in the PR, rollback drill returns `404`,
rollout plan committed, no secret material in the PR.
