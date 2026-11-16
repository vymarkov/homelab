# ADR-035: Cluster parameters (base_domain, ts_suffix) for Argo CD values

- Status: Accepted (2026-11-15)
- Date: 2026-11-15
- Deciders: repository owner
- Related:
  - [Issue #112](https://github.com/vymarkov/k8s-homelab/issues/112)
    (ADR-034 hardcoded-parameter inventory: public reusable repo, private
    deployments consume it)
  - [ADR-003](ADR-003-two-command-platform-bootstrap.md) (`root` Application
    owned by Terraform)
  - [ADR-033](ADR-033-prefer-git-over-runtime-scripts.md) (Git/Terraform over
    runtime mutation)
  - `terraform/argocd.tf`, `argocd/bootstrap/applicationset.yaml`,
    `argocd/bootstrap/hermes-roster-applicationset.yaml`

## Context

Terraform already derives every MagicDNS name from two inputs:
`https://<app>${local.ts_suffix}.${var.tailnet_network_name}.ts.net`, with
`ts_suffix = env == "prod" ? "" : "-${env}"`. The Argo CD side had no such
input, so the tailnet (`tail…`) and one worker's suffix
(`-homelab-sandbox-101`) were literals in values files. Nobody else could
reuse those values, and a new worker or tailnet needed hand edits (a k3d
cluster on any other worker got the wrong hostnames).

Issue #112 listed three native options:

1. Short hostnames only (the Tailscale operator appends `.<tailnet>.ts.net`).
2. Global values: bootstrap inputs `tailnet` + `ts_suffix`, passed by the
   ApplicationSet into each Application; charts build the URLs.
3. Full URLs as literals in private values (ADR-034 multi-source).

Rule from the issue: 1 + 3, unless more than ~5–6 FQDNs remain after option 1.

**Measured after option 1** (2026-11-15). Every Tailscale Ingress
`hosts`/`tls` entry was already short, so option 1 removed nothing. Still
literal:

| App | Field | Files | Count |
| --- | --- | --- | --- |
| hermes | `dashboard.publicUrl` | prod, k3d | 2 |
| hermes | `gethomepage.dev/href` | prod, k3d | 2 |
| onetimesecret | `gethomepage.dev/href` | values, prod, k3d | 3 |
| atuin | `homepage.href` | `features.yaml` | 1 |

That is 8 FQDNs (4 distinct per profile), plus 6 short hosts that carry the
worker suffix (hermes ×4, onetimesecret ×2). Option 1 + 3 would have left
the worker suffix as one private file per worker.

## Decision

**Option 2.** Terraform is the single source of `baseDomain` and `tsSuffix`;
Argo CD receives them and builds hostnames the same way Terraform does.

1. **Git defaults are empty.** `argocd/bootstrap/applicationset.yaml` sets
   `values: {baseDomain: "", tsSuffix: ""}` on the base git generator
   (`features.yaml`); the merge generator keeps them on every item.
   `hermes-roster` carries the same keys on its one list element.
2. **Terraform fills them in.** `kubernetes_manifest.argocd_root` adds
   `spec.source.kustomize.patches` (JSON6902 `replace`) for both
   ApplicationSets, from `local.base_domain` and `local.ts_suffix`,
   on every profile. `replace` fails the kustomize build if a generator path
   moves; a missing leaf key, though, is added silently, so
   `check-homepage-appset.sh` asserts both keys exist in Git.
3. **app-template apps** (`chart: app-template`) get
   `helm.valuesObject.global.{baseDomain,tsSuffix}`. app-template `tpl()`s
   ingress hosts and annotations, so values files write
   `host: "onetimesecret{{ .Values.global.tsSuffix }}"` and
   `href: "https://onetimesecret{{ .Values.global.tsSuffix }}.{{ .Values.global.baseDomain }}"`.
   A features `homepage` block now takes `host` (short name), not `href`; the
   template builds `https://<host><tsSuffix>.<baseDomain>`.
4. **hermes-agent** (jyje chart 1.23.0) does not `tpl()` ingress hosts,
   annotations or `dashboard.publicUrl`, and its values schema rejects a
   `global` key. `hermes-roster` therefore builds `publicUrl`, the Homepage
   href, `ingress.hosts`/`tls` and the API Ingress (`extraResources`) from
   the roster entry's `host` / `apiHost` (`roster/leader.yaml`). No wrapper
   chart.
5. **Dead variable removed.** `pocketid_coder_callback_urls` was unused:
   `pocketid_client.coder` already derives
   `${local.coder_access_url}/api/v2/users/oidc/callback`. The variable and
   its `examples/*` passthroughs (which pinned the prod URL even on k3d) are
   gone.
6. **Guard.** `scripts/check-homepage-appset.sh` asserts the derived values
   and fails if `argocd/` contains a tailnet-shaped (`tail` + hex),
   `homelab-sandbox-<n>` or `.ts.net` literal outside comments.
7. **Base domain.** Hosts are built from a generic `base_domain`
   (Terraform `var.base_domain`, `local.base_domain`; Argo `baseDomain`),
   not from `<tailnet>.ts.net` directly. Unset, it defaults to
   `<tailnet_network_name>.ts.net`, so rendered hostnames do not change at
   runtime. The Tailscale-only parts stay Tailscale: ingress class
   `tailscale`, short `tls.hosts`, the operator FQDN for Backstage remotes,
   ACLs and the CoreDNS `ts.net` forward. The owner decision (2026-11-16) is
   to stay Tailscale-only; the rename only means a later provider switch
   changes one input instead of every hostname formula.

Worker names stay per machine (`env` / `HOSTNAME` in the k3d wrapper) and
never get a public default.

## Consequences

- **One formula, two engines.** Terraform-owned Ingresses and Argo-owned
  ones resolve to the same names on every cluster; a new worker or tailnet
  needs only `env` + `tailnet_network_name` (`base_domain` follows).
- **`base_domain` override is not a provider switch.** Tailscale Ingresses
  only answer on `<tailnet>.ts.net`; setting another domain without a
  matching exposure provider breaks every URL. `ts_suffix` keeps its name.
- **Break-glass loses the parameters.** `kubectl apply -f argocd/root-app.yaml`
  has no patches: apps sync with prod-style short hosts and `https://<app>.`
  URLs until the next `terraform apply`. Documented in `root-app.yaml`.
- **New app-template apps** should write hosts as
  `<app>{{ .Values.global.tsSuffix }}`. Charts that do not `tpl()` values
  need their own ApplicationSet template (as hermes) or a wrapper chart.
- **Tailnet is visible in `Application/root`.** It already was, in every
  hostname and in `ConfigMap/pocket-id-public`; it is not a secret.
- **Out of scope here:** `catalog-info.yaml` (static Backstage link to prod
  Coder by design, ADR-018), `.github/workflows/runner-probe.yaml`
  (`POCKET_ID_HOST`, owner's runner), and docs. These follow the ADR-034
  public/private split.
