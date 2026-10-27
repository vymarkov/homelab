# ADR-022: Backstage Argo CD community plugin (local instance)

- Status: Proposed
- Date: 2026-10-27
- Deciders: Vitaly Markov
- Related: [ADR-018](ADR-018-backstage.md) (Backstage image + catalog),
  [ADR-021](ADR-021-backstage-kubernetes-plugin.md) (Kubernetes plugin; Lifecycle
  tab prerequisite), [ADR-019](ADR-019-shared-platform-namespaces.md),
  [ADR-015](ADR-015-stakater-reloader.md), [ADR-002](ADR-002-argocd-gitops-minimal-terraform.md),
  [ADR-005](ADR-005-sops-in-cluster.md)

## Context

Backstage 1.56 runs in `platform-apps` with the new frontend and backend systems
(ADR-018). ADR-021 added `@backstage/plugin-kubernetes` so a catalog entity can
show pods. The next useful tab is the matching Argo CD Application.

This ADR covers **one local Argo CD**: the instance Terraform already installs
(`helm_release.argocd` in namespace `argocd`). Remote Argo instances and DR are
out of scope; they wait on ADR-021's remote step.

Constraints:

- Day-2 app secrets go through SOPS or a TF-seeded Secret (ADR-005 bootstrap
  exception, same shape as `backstage-github`). Do not put the Argo JWT in Helm
  values or a ConfigMap.
- ADR-019: no Role in `platform-apps` that can read Secrets except Reloader.
  Backstage already has its own ServiceAccount.
- Agents never apply prod. The Backstage Argo JWT is minted by Terraform
  (`argocd_account_token`); `cursor-mcp` stays hand-minted
  (`docs/argocd-mcp-cursor.md`).

### Findings (packages 2026-10-27; k3d notes where marked)

**F1. Packages.** `@backstage-community/plugin-argocd@3.1.3` default export is a
`FrontendPlugin` (`exports["."]`, `dist/index.d.ts`). Entity tabs
`deployment-lifecycle` (`/deployment-lifecycle`) and `deployment-summary`
(`/deployment-summary`) register via `EntityContentBlueprint`, filtered by
`isArgocdConfigured` (`argocd/app-name` **or** `argocd/app-selector`; both on
one entity throw). `argocd/instance-name` is optional but advised. Tabs use
`if: { permissions: { $contains: "argocd.view.read#read" } }`.

**F2. Permissions.** `app-config.yaml` has `permission.enabled: false`
(ADR-018 Decision 2.4). There is no permission-backend in the image. The tab
`if` predicate still names `argocd.view.read`; with the policy engine off,
Backstage treats signed-in users as allowed (same pattern as kubernetes
permissions in ADR-021 F1). **k3d 2026-10-27:** signed-in user sees the
Deployment dropdown (Lifecycle + Summary) on annotated `atuin`.

**F3. Backend.** `@backstage-community/plugin-argocd-backend@1.7.2` is a new
backend plugin: `backend.add(import('@backstage-community/plugin-argocd-backend'))`.
Config (schema `config.schema.json`): `argocd.appLocatorMethods[]` with
`type` + `instances[]` of `{name, url}` required; `token` optional
(`getOptionalString`). `argocd.localDevelopment` is **not** in the JSON schema;
`ArgoCDService` reads it with `getOptionalBoolean` and, if true, sets a global
undici agent with `rejectUnauthorized: false`. We do **not** set it. Plain
`http://` to in-cluster Argo is enough (`server.insecure`, Service port 80).

**F4. Empty instance list.** Listing an instance without a token falls back to
default username/password `admin`/`password` (`ArgoCDService` constructor).
ConfigMap `backstage-argocd` always exists when `backstage_enabled`; `instances`
is `[]` unless `backstage_enabled && argocd_enabled` (the token resource's
count). Chart env `ARGOCD_AUTH_TOKEN` uses `secretKeyRef.optional: true` so the
pod can start in the window before `argocd_account_token` exists.

**F5. Kubernetes coupling.** Deployment Lifecycle imports
`useKubernetesObjects` from `@backstage/plugin-kubernetes-react` (Rollouts
helper `useArgoRollouts.esm.js`). Deployment Summary does not. Kubernetes
frontend is already in the app (ADR-021). This repo has **no Argo Rollouts**
(no Rollout/AnalysisRun CRs, no `argoproj.io` rollouts in Helm/Argo paths).
We do **not** add `kubernetes.customResources` or extra ClusterRole rules for
`argoproj.io`. The Lifecycle tab still uses the existing Kubernetes objects
for the entity.

**F6. Version skew (yarn why + nested node_modules).**

| Package | App / kubernetes plugin | Argo CD 3.1.3 / backend 1.7.2 |
|---|---|---|
| `@backstage/plugin-kubernetes-react` | **0.6.1** (nested under `plugin-kubernetes`) | **0.5.23** (hoisted; `^0.5.23`) |
| `@backstage/ui` | **0.19.0** (`^0.19.0`) | **0.17.1** (`^0.17.1`) |
| `@backstage/backend-defaults` | **0.18.1** (`^0.18.1`) | **0.17.8** (`^0.17.8`) |

Both `kubernetes-react` copies declare `kubernetesApiRef` id
`plugin.kubernetes.service`. Yarn install and `yarn tsc` / `yarn build:backend`
succeed with the duplicate trees. **k3d 2026-10-27:** Deployment Lifecycle
rendered (`app-atuin` Synced/Healthy, 3 resources). No `kubernetesApiRef` /
“cannot find api” error. Skew remains a yarn-tree cost, not a runtime
blocker on this image.

**F7. Write action vs readonly role.** The backend registers Actions API action
`create-resources` (`readOnly: false`). Account `backstage` is `role:readonly`,
same as `cursor-mcp`. A create/sync call must fail with Argo RBAC (403). We do
not install Scaffolder. Read actions (`find-applications`, `get-application`,
…) are the intended path. **k3d 2026-10-27:** from the Backstage pod, GET
`/api/v1/applications` 200 (18 items); POST Application 403 (`denied`).

**F8. Argo service.** `terraform/argocd.tf`: Helm release name `argocd`,
`server.extraArgs = ["--insecure"]`, `configs.params.server.insecure = true`,
Ingress backend Service `argocd-server` port **80**. URL:
`http://argocd-server.argocd.svc.cluster.local`.

**F9. Catalog Applications** (`argocd/config/features.yaml` names):
`app-atuin`, `platform-coder`, `platform-pocket-id`, `app-backstage`.
Argo CD itself is the TF Helm release, not an Application — Component `argocd`
gets Kubernetes annotations only.

**F10. NetworkPolicy.** `terraform/network-policies.tf` is **ingress-only**;
egress is open. Backstage in `platform-apps` can reach `argocd-server` without
a new egress rule. No extra policy.

**F11. Token mint via Terraform (chosen).** Provider `argoproj-labs/argocd`
`~> 7.11`, resource `argocd_account_token` for account `backstage`, no
`expires_in`. `Configure()` only stores config; `InitClients` (port-forward +
login) runs when the token resource is in the graph.

Reach: **not the Tailscale URL.** The provider uses
`port_forward_with_namespace = "argocd"`, `plain_text = true`, `insecure = true`,
admin password from `random_password.argocd_admin` — the same kubeconfig as
`helm` / `kubernetes` (`KUBECONFIG` / `KUBE_CONFIG_PATH`). Prod apply is a
machine that already talks to the API server (Talos kubeconfig). k3d apply is
`just provision` after `k3d-up`. `cursor-mcp` stays hand-minted (needs a JWT in
local `.env`; see `docs/argocd-mcp-cursor.md`).

State: the JWT is sensitive in state. Prod/DR use the **Neon `pg` backend**
(`terraform/backend.tf`, `sslmode=require`); Neon encrypts storage at rest.
k3d uses **unencrypted local** `examples/complete/terraform.tfstate`
(gitignored).

Bootstrap (`just provision`): (1) apply Helm Argo (`wait = true`) while the
token resource still `depends_on` that release — `InitClients` has not run
yet if the token is not in the current graph, or runs after Helm when both
are in one apply; (2) later applies mint the JWT now that `argocd-server` is
Ready and `accounts.backstage` is in the CM; (3) Secret + ConfigMap instance
`local` appear; Reloader restarts Backstage. DR does not set
`backstage_enabled`, so the token resource is absent and the provider never
calls `InitClients`.

## Decision

1. **Packages:** `@backstage-community/plugin-argocd@3.1.3` default export in
   `packages/app/src/App.tsx`; `@backstage-community/plugin-argocd-backend@1.7.2`
   via `backend.add(...)`. No translations module. No `argocd.localDevelopment`.
2. **Local instance only:** name `local`, URL in F8, token from env
   `ARGOCD_AUTH_TOKEN`. Skip the instance when the token resource is absent
   (F4).
3. **Argo account `backstage`:** `accounts.backstage = apiKey` and
   `g, backstage, role:readonly` in `terraform/argocd.tf`. Terraform mints the
   JWT with `argocd_account_token.backstage` (F11) and writes Secret
   `backstage-argocd` (`ARGOCD_AUTH_TOKEN`) in `platform-apps`. No SOPS tfvar.
   Reloader secret list includes it; chart mounts the env var optionally.
4. **Catalog:** `argocd/app-name` + `argocd/instance-name: local` on Components
   `atuin`, `coder`, `pocket-id`, `backstage` only (F9). Never both
   `app-name` and `app-selector`.
5. **No Rollouts:** no extra `customResources` / `argoproj.io` RBAC (F5).
6. **Image:** keep `argocd/apps/backstage/values.yaml` on the current
   `sha-7fabee6` digest pin until Vitaly runs `workflow_dispatch` for this
   branch and a **separate** commit pins `sha-<7>` + digest. Do not claim a
   GHCR tag that does not exist. Do not remove `workflow_dispatch`.
7. **Remote Argo / DR:** later, with ADR-021 remotes.

## Alternatives considered

### Hand-minted JWT in a SOPS tfvar
Same as `cursor-mcp`. Extra toil each cluster; Secret only after a human
step. **Rejected** (Vitaly, 2026-10-27): Terraform mints the token.

### `argocd_account_token` via Tailscale `server_addr`
Would need MagicDNS and a live Ingress during apply (Let's Encrypt, CI).
**Rejected** in favour of kube port-forward (F11), which matches Helm.

### Anonymous Argo CD API
Would avoid a token. Homelab Argo is not anonymous; `role:readonly` on a
dedicated account is the existing MCP pattern. **Rejected.**

### Deployment Summary only (skip Lifecycle / skip kubernetes-react)
Smaller dependency surface, no 0.5.23 vs 0.6.1 duplicate. Loses the tab the
plugin is known for and that ADR-021 was meant to unlock. **Rejected.** k3d
Lifecycle rendered; the duplicate ApiRef did not fail.

## Consequences

- The Backstage Argo JWT lives in Terraform state (Neon at rest for prod/DR;
  local file on k3d). Rotating it is `terraform apply` (replace the token
  resource) plus Reloader.
- Duplicate `@backstage/plugin-kubernetes-react`, `@backstage/ui`, and
  `@backstage/backend-defaults` in the yarn tree (F6; still a pin cost).
- `create-resources` is registered but must fail for `role:readonly`.
- Catalog location is still `blob/master/catalog-info.yaml`; annotations
  appear on Backstage only after this PR is on the ref the catalog reads
  (usually master after merge).
- **Agents never apply prod.**

## Production apply order (Vitaly)

Agents do not run these steps.

1. Merge is **not** required first for TF, but the image pin on master still
   lacks the plugin until a publish + values bump. Practical order:
2. **Terraform apply on prod** from this PR (or master after merge), from a
   kubecontext that can port-forward to `argocd-server` (same as Helm). One
   apply: Argo CM account `backstage` + RBAC, `argocd_account_token`, Secret
   `backstage-argocd`, ConfigMap instance `local`. Reloader restarts Backstage.
3. **`workflow_dispatch`** on `.github/workflows/backstage-image.yml` for the
   commit that contains the plugin source. Wait for
   `ghcr.io/vymarkov/backstage:sha-<7>`.
4. **Separate commit**: pin `argocd/apps/backstage/values.yaml` `tag` +
   `digest` to that image. Argo autoSync rolls the Deployment.
5. Do not merge until Vitaly says «мерджи».

k3d: `just provision` after Argo Helm exists (the recipe's first steps). The
token resource `depends_on` `helm_release.argocd`.

## Open questions

1. Duplication (F6): Lifecycle rendered on k3d; keep the 3.1.3 / 1.7.2 pins.
   Revisit only if a community release aligns with Backstage 1.56 without
   the nested `plugin-kubernetes-react@0.5.23`.
2. Image bump: `workflow_dispatch` of `.github/workflows/backstage-image.yml`
   on this PR branch, then a **separate** commit pinning `sha-<7>` + GHCR
   digest in `argocd/apps/backstage/values.yaml`. This worker has no
   `GITHUB_TOKEN` / `gh` login, so it cannot dispatch or pin. Do not claim
   a tag that was not published.

## Test plan

Offline: `yarn why`; `yarn tsc`; `yarn build:backend`; `just backstage-check`.
k3d: one `just provision`; Secret present (values not printed); tabs;
Lifecycle vs duplicate kubernetes-react; create-resources fails readonly;
empty instance list when the token resource is absent. No prod/DR apply.
