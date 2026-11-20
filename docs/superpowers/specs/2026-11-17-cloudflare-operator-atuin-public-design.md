# Design: Public Atuin via adyanth/cloudflare-operator (alongside Tailscale)

- **Date:** 2026-11-17
- **Status:** approved (owner decision 2026-11-17); ADR at
  docs/decisions/ADR-036-cloudflare-operator-atuin-public.md
- **Related:** ADR-002, ADR-003, ADR-005, ADR-006, ADR-015, ADR-019,
  ADR-033, ADR-035 (open PR #113), the 2026-11-08
  [remove-cloudflare-linkding design](2026-11-08-remove-cloudflare-linkding-design.md)
- **This document is the implementable design.** The ADR is the decision
  record. Neither file installs anything.

## Goal

Expose Atuin on a public hostname through a Cloudflare Tunnel, keep the
existing Tailscale Ingress (and open registration there), leave Pocket ID
Tailscale-only, and deploy the operator even when no Cloudflare token is
configured — as long as it does not crash.

## Decisions (locked)

| # | Decision | Choice |
| --- | --- | --- |
| 1 | Public apps | Atuin only. Pocket ID stays Tailscale-only. |
| 2 | Operator | `adyanth/cloudflare-operator` v0.14.0 (commit `82772f50`), not STRRL |
| 3 | Form | New ADR-036 (do not amend an accepted ADR) |
| 4 | Token gate | Operator always deployed; `ClusterTunnel` / `TunnelBinding` / token Secret / WAF only when `cloudflare_api_token` is set |
| 5 | cert-manager / webhook | Do not install cert-manager. Custom Kustomize overlay disables the webhook. Write `ClusterTunnel` as `v1alpha2` and `TunnelBinding` as `v1alpha1`. Re-check the overlay on every operator upgrade. |
| 6 | Public hostname | `public_domain` + `atuin_public_subdomain` (default `atuin`) |
| 7 | Public-host protection | Cloudflare custom WAF rule: block `POST /register` on the public host. No Access. Registration stays open on the Tailscale host. |
| 8 | NetworkPolicy for `cloudflared` | No (future hardening only) |
| 9 | Atuin image | Stay on `18.24.2`. Do not bump to `18.24.3` for `admin user create`. |

## Current state

- Atuin is Argo `app-atuin` (app-template 4.6.2) in namespace `atuin`,
  image `ghcr.io/atuinsh/atuin:18.24.2`, port 8888,
  `ATUIN_OPEN_REGISTRATION: "true"`. Ingress class `tailscale`, host
  `atuin{{ .Values.global.tsSuffix }}` (ADR-035).
- The Cloudflare provider, `terraform/cloudflare-tunnel.tf`, Linkding,
  and the Terraform-owned `cloudflared` Deployment were removed
  (2026-11-08 design). This design does not revive that pattern.
- ADR-035 / PR #113 (not necessarily merged yet) has Terraform replace
  ApplicationSet git-generator `values` (`baseDomain`, `tsSuffix`) via
  `spec.source.kustomize.patches` on `Application/root`.

## Native vs custom

| Piece | Native or custom |
| --- | --- |
| Operator install from Git tag via Kustomize | **Native** (upstream getting-started) |
| Image `ghcr.io/adyanth/cloudflare-operator:0.14.0` | **Native published image.** Upstream `config/default` still says `controller:latest`; pinning the GHCR tag (and recording the digest in the implement PR) is required. Do not use `docker.io/adyanth/cloudflare-operator` — Docker Hub has no `0.14.0` tag. |
| Webhook disabled, no cert-manager, conversion stanza removed | **Custom** overlay. Re-check on every upgrade. Must also drop `manager_webhook_patch.yaml` (it mounts `webhook-server-cert`). |
| Operator idle without CRs; requeue if a CR exists and the Secret is missing | **Native** |
| Operator creates tunnel, `cloudflared` Deployment, ConfigMap, proxied CNAME | **Native** |
| `TunnelBinding` restarts `cloudflared` on route change | **Native** (short blip) |
| API token Secret created by Terraform | **Bootstrap exception** (ADR-005), same class as Tailscale OAuth — not SopsSecret. See "Why not SopsSecret". |
| ApplicationSet values flag + public domain/account fields from Terraform | **Native repo path** (ADR-035 / PR #113) |
| WAF custom rule in Terraform | **Native** Cloudflare / provider. Token needs an extra WAF/ruleset scope beyond the operator docs. |
| NetworkPolicy around `cloudflared` | Not in this change |

## The how

### Operator Application (always on)

- New `features.yaml` entry, `enabled: "true"`, `autoSync: "true"`,
  `sourceKind: directory`, path to a Kustomize overlay under
  `argocd/platform/cloudflare-operator/` (or `argocd/apps/cloudflare-operator/`).
  Wave before the token-gated CRs (e.g. `"0"` or `"5"`).
  `namespace: cloudflare-operator-system`, `createNamespace: "false"`.
- Overlay shape (custom, documented in a short README next to it):
  1. Compose upstream `config/crd/bases` (the four CRD YAMLs),
     `config/rbac`, `config/manager`, and `config/default/metrics_service.yaml`
     at `ref=v0.14.0`. Do **not** include `config/default` or
     `config/crd` as a single remote resource: `config/default` turns
     on webhook + cert-manager, and `config/crd/kustomization.yaml`
     applies `webhook_in_clustertunnels.yaml` plus cert-manager CA
     injection patches. `config/crd` also says it is not meant to be
     built on its own (it expects names from `config/default`).
  2. Patch the manager image to
     `ghcr.io/adyanth/cloudflare-operator:0.14.0`.
  3. Set env `ENABLE_WEBHOOKS=false`. Do not mount
     `webhook-server-cert`.
  4. Leave `spec.conversion` off the `clustertunnels` CRD.

### Token-gated CRs

Extend the ADR-035 git-generator `values` (Git defaults empty / `"false"`;
Terraform `replace`s the map when applying `Application/root`) with:

- `cloudflarePublicEnabled` (`"true"` only when the token is set)
- `publicDomain`, `atuinPublicSubdomain`, `cloudflareAccountId`
  (empty in Git; filled only when the token is set)

Generate `ClusterTunnel` + `TunnelBinding` **only** when
`cloudflarePublicEnabled` is `"true"`. Do not JSON6902-patch a
`features.yaml` item by list index.

Directory apps cannot substitute `publicDomain`. Pass the keys through
the same ApplicationSet `values` into `app-atuin` as
`helm.valuesObject.global.*` (already done for `baseDomain` /
`tsSuffix`). Prefer app-template `extraObjects`, `tpl()`ed and gated
on the flag, **if** the Argo project allows a cluster-scoped
`ClusterTunnel` from that Application. If it does not, add a dedicated
Application whose values come from the same keys (ClusterTunnel at
cluster scope; `TunnelBinding` in namespace `atuin`).

Write `ClusterTunnel` as `networking.cfargotunnel.com/v1alpha2`.
`TunnelBinding` has no `v1alpha2` at this tag; write
`networking.cfargotunnel.com/v1alpha1`.

`ClusterTunnel` (cluster-scoped), sketch:

```yaml
apiVersion: networking.cfargotunnel.com/v1alpha2
kind: ClusterTunnel
metadata:
  name: homelab-public
spec:
  newTunnel:
    name: k8s-homelab-public   # stable; do not include a personal name
  cloudflare:
    domain: <publicDomain>
    secret: cloudflare-secrets
    accountId: <cloudflareAccountId>
    apiTokenKey: CLOUDFLARE_API_TOKEN
```

`TunnelBinding` (namespaced, in `atuin`):

```yaml
apiVersion: networking.cfargotunnel.com/v1alpha1
kind: TunnelBinding
# TunnelBinding has no v1alpha2 API in this operator tag; v1alpha1 is
# the storage version for this kind. ClusterTunnel/Tunnel stay v1alpha2.
metadata:
  name: atuin-public
  namespace: atuin
subjects:
  # name = the Service (v0.14.0 ignores spec.target and derives
  # http://<svc>.<ns>.svc:<port> from the Service in the binding namespace).
  - name: app-atuin
    spec:
      fqdn: <atuinPublicSubdomain>.<publicDomain>
tunnelRef:
  kind: ClusterTunnel
  name: homelab-public
```

The implement PR must render `app-atuin` and use the real Service name
(likely `app-atuin`, not assumed here). `preserveResourcesOnDeletion`
stays the ApplicationSet default so flipping `enabled` does not cascade
delete; turning the values flag off is still an explicit teardown of the
CRs and, via the operator finalizer, of the Cloudflare tunnel and DNS.

### Terraform (minimal bootstrap)

**Assumptions and version floor.** Runtime is Terraform (not OpenTofu),
pinned in devbox as `terraform@1.15.0`. Root module is `terraform/`;
callers are `examples/complete` (k3d), `examples/disaster-recovery`, and
prod (owner apply only, existing remote state). Add `cloudflare/cloudflare`
to `required_providers` and pin a version in the lock file. Do not apply
the root module against k3d; k3d uses `examples/complete`.

**Risks this outline addresses:** secret exposure (token in state and in
a Kubernetes Secret), blast radius (unset token destroys the public
edge), identity churn (no list-index `count` on `features.yaml` or on a
bundle of unrelated resources), provider configuration when the token is
absent, CI drift (unpinned provider).

Variables (`terraform/variables.tf`):

- `cloudflare_api_token` — `string`, `sensitive = true`, `default = null`,
  `nullable = true`
- `cloudflare_account_id` — `string`, default `""`
- `public_domain` — `string`, default `""`
- `atuin_public_subdomain` — `string`, default `"atuin"`

Gate:

```hcl
locals {
  cloudflare_public_enabled = (
    var.cloudflare_api_token != null &&
    var.cloudflare_api_token != ""
  )
}
```

Use `for_each` with a known key (e.g. `toset(local.cloudflare_public_enabled ? ["atuin"] : [])`)
or a single `count` on a small, dedicated set of resources in
`terraform/cloudflare.tf` (new file). Do not put an index-based `count`
on a list that can be reordered. When enabled, a precondition requires
non-empty `cloudflare_account_id` and `public_domain`.

Resources, only when enabled:

1. `kubernetes_namespace_v1` for `cloudflare-operator-system` is **always**
   created (operator always deploys). Not gated on the token.
2. `kubernetes_secret_v1` `cloudflare-secrets` in that namespace; data key
   `CLOUDFLARE_API_TOKEN`. Do not put the token in Helm values.
3. Cloudflare zone data source looked up by `public_domain`.
4. Custom WAF / ruleset resource: if `http.request.method eq "POST"` and
   the hostname is the public Atuin FQDN and the URI path is `/register`,
   block. Only this host; do not attach the rule to the whole zone's
   other hostnames unless the product requires a zone-wide ruleset with a
   hostname predicate (prefer the tighter form).
5. ADR-035 `argocd_root_kustomize_patches`: the homelab ApplicationSet
   git-generator `values` `replace` grows to include the four keys
   above. Keep a single replace of the `values` map so the patch stays
   one field manager and one path. Update
   `scripts/check-homepage-appset.sh` (or a sibling check) to assert the
   new Git default keys exist, as ADR-035 does for `baseDomain` /
   `tsSuffix`.

Provider: always declared. `api_token` must be a non-empty string for
provider configuration even when no resources are created. Use a
non-functional placeholder (e.g. `coalesce(var.cloudflare_api_token, "not-configured")`)
and never let that placeholder create API-backed resources or the
Secret. Do not call zone data sources when the real token is unset.

**Why not SopsSecret.** Terraform has to call the Cloudflare API (WAF,
zone lookup) with this token, and the operator has to read the same
value from a Kubernetes Secret. Encrypted `SopsSecret` CRs in Git cannot
configure the Terraform provider. The token is a per-cluster cloud-API
credential supplied at apply, like Tailscale OAuth, not a day-2 app
password. Exception is documented in ADR-036.

**Examples.** No new `variable` blocks under `examples/`. Leave the token
unset in `examples/complete` and `examples/disaster-recovery` so `plan`
does not need Cloudflare credentials and creates no tunnel. Optional
passthrough from `local.secrets` may be added later if the owner wants
a k3d public-edge test; it is not required for the k3d check below.
Prod: token in that cluster's encrypted tfvars.

**Validation (implement PR, not this docs PR).**
`terraform fmt -check`, `terraform validate`, and `terraform plan`
in `examples/complete` (token unset) and a token-set plan artifact
reviewed before any owner apply. No `terraform apply` to prod, and no
`destroy`, from an agent.

**Rollback.** Unsetting the token and applying deletes the Secret, the
WAF rule, and the Argo flag, which deletes the CRs; the operator
finalizer then deletes the Cloudflare tunnel and DNS. That is
destructive. Show a `terraform plan` (and, if destroying leftover
Cloudflare objects by hand, a plan) to the owner and wait. Keep the
plan artifact.

### Reloader, OIDC, secrets

- Reloader is out of scope: nothing we ship mounts the token Secret.
  The operator reads it on reconcile; `cloudflared` is operator-managed.
- OIDC / Pocket ID in front of public Atuin: considered and rejected
  (ADR-036 Decision 7).
- Do not print the token, SOPS plaintext, or age keys.

## Files to add or change (implement PR)

| Path | Change |
| --- | --- |
| `argocd/platform/cloudflare-operator/` (or `argocd/apps/cloudflare-operator/`) | New Kustomize overlay: remote bases at `v0.14.0`, image pin, webhook disabled, short README of the custom bits to re-check on upgrade |
| `argocd/config/features.yaml` | `platform-cloudflare-operator` enabled by default; `createNamespace: "false"` |
| `argocd/bootstrap/applicationset.yaml` | Git-generator `values` defaults for `cloudflarePublicEnabled` (`"false"`) and the three public string keys (`""`); generation of the CRs only when the flag is `"true"` |
| `argocd/apps/atuin/values.yaml` (or a dedicated Application) | Token-gated `ClusterTunnel` (`v1alpha2`) + `TunnelBinding` (`v1alpha1`), values from `global.*` |
| `terraform/variables.tf` | The four variables |
| `terraform/providers.tf` + `.terraform.lock.hcl` | Pin `cloudflare/cloudflare` |
| `terraform/cloudflare.tf` (new) | Namespace (always), Secret / zone / WAF (gated) |
| `terraform/namespaces.tf` | Or put the always-on namespace here, consistent with existing style |
| `terraform/argocd.tf` / `locals.tf` | Extend the ADR-035 values patch |
| `terraform/terraform.enc.tfvars` / `.env.example` | Prod placeholder names only; no secret values in the docs PR |
| `scripts/check-homepage-appset.sh` (or sibling) | Assert the new values keys exist in Git |
| `examples/complete/*`, `examples/disaster-recovery/*` | Provider init must work with the token unset; no new example `variable` blocks |
| `docs/decisions/ADR-002-*.md`, `ADR-003-*.md` | One-line inventory pointer only, in the implement PR |
| `docs/decisions/ADR-036-*.md`, this spec | Already written in the docs PR |

## Validation / success criteria

1. **Docs PR:** ADR-036 and this spec only. No cluster changes.
2. **Implement, offline:** overlay builds (`kustomize` / `kubectl
   kustomize`) and does not include webhook or cert-manager objects;
   manager env has `ENABLE_WEBHOOKS=false`; image is the GHCR pin; CRs
   are not rendered when the flag is `"false"`; `scripts/check-*.sh`
   that cover ApplicationSet values still pass; `terraform validate`
   and `examples/complete` plan succeed with no token.
3. **Implement, k3d on a private `homelab-sandbox` worker:** operator
   Application Synced/Healthy; no crashloop; no `ClusterTunnel` (or
   `TunnelBinding`) when the token is unset.
4. **Real tunnel:** owner apply with a real token; public host serves
   Atuin; `POST /register` on the public host is blocked; Tailscale
   host still allows registration and existing CLI sync; Pocket ID
   unchanged.

## Risks

| Risk | Mitigation |
| --- | --- |
| Alpha operator / overlay drift on upgrade | Pin tag + image; README checklist; re-check custom overlay |
| `manager_webhook_patch.yaml` left in place | Overlay must drop it; k3d check fails on crashloop if missed |
| No `0.14.0` image on Docker Hub | Pin `ghcr.io/adyanth/cloudflare-operator:0.14.0`; record digest in the implement PR |
| Unsetting the token deletes the Cloudflare tunnel | Document as destructive; review plan; owner-only prod |
| Token in Terraform state | `sensitive = true`; encrypted tfvars; restricted state backend |
| Provider requires a token even when unused | Placeholder for configuration only; no resources, no data sources |
| Cloudflare sees TLS-terminated traffic | Accepted; payloads stay client-side encrypted; only Atuin is public |
| `cloudflared` restart blip on route change | Native; accepted |
| WAF rule too broad | Hostname + method + path predicate; only `/register` |
| ADR-035 not yet on the target branch | Implement PR depends on PR #113; do not invent a second path |
| Custom Rules cap on the Free plan | One hostname-scoped rule; confirm remaining slots on the account |
| Public hostname already has a DNS record | Operator default `--overwrite-unmanaged-dns=false`; delete the leftover record rather than enabling overwrite |

## Alternatives rejected

- STRRL/cloudflare-tunnel-ingress-controller
- Install cert-manager and keep the conversion webhook
- Close registration everywhere and use `atuin-server admin user create`
  (requires Atuin ≥ 18.24.3)
- Cloudflare Access, including a service token for the CLI
- NetworkPolicy for `cloudflared` (deferred)
- Reviving the Terraform-owned tunnel + `cloudflared` Deployment

## Out of scope

- Making Pocket ID, Docker registry, S3/Garage, or Verdaccio public
- Bumping the Atuin image
- Merging this or the implement PR without an explicit owner word
- Agent apply to prod, `just destroy`, or deleting Tailscale devices / CRDs
- A second public app (would be another `TunnelBinding` on the same
  `ClusterTunnel`, under a later decision)
