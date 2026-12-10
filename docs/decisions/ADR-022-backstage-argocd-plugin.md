# ADR-022: Backstage Argo CD community plugin (local instance)

- Status: Proposed
- Date: 2026-10-27
- Deciders: owner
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
  (`argocd_account_token`). Hand-minted token **Rejected** (owner,
  2026-10-27: «Токен створити через terraform»). `cursor-mcp` stays
  hand-minted (`docs/argocd-mcp-cursor.md`).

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

**F7. Write action vs custom role.** The backend registers Actions API action
`create-resources` (`readOnly: false`). Account `backstage` uses custom
`role:backstage` (`applications, get, */*` only — not `role:readonly`).
Create/sync/logs/clusters/projects/repositories/exec/action must fail with
Argo RBAC (403). We do not install Scaffolder. Read actions
(`find-applications`, `get-application`, …) are the intended path.
**k3d 2026-10-27:** GET `/api/v1/applications` 200; GET `app-atuin` 200;
POST Application 403 (`sub: backstage`); logs GET 403. Plugin HTTP
paths are applications list/get/revision metadata. Lifecycle/Summary
rendered earlier on `sha-ad42fe7` with `role:readonly`; after
`role:backstage` the same GET applications 200 holds on `sha-a09e974`.

**F8. Argo service.** `terraform/argocd.tf`: Helm release name `argocd`,
`server.extraArgs = ["--insecure"]`, `configs.params.server.insecure = true`,
Ingress backend Service `argocd-server` port **80**. URL:
`http://argocd-server.argocd.svc.cluster.local`. Browser links use the same
value (F12).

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
admin password from `random_password.argocd_admin`.

**Every prod `plan` / `apply` (and any Read of `argocd_account_token`) needs
a live port-forward to `argocd-server` plus admin login.**
`argoproj-labs/argocd` uses **`KUBECONFIG` / current-context** for that
forward. HashiCorp `helm` / `kubernetes` use **`KUBE_CONFIG_PATH`**. Setting
only one of them is not enough: a plan that never touches the token still
**Reads** it if it is in state, and that Read still `InitClients`. Export
both to the same kubeconfig (k3d: `eval "$(just k3d-env)"`). Prod apply is a
machine that already talks to the API server (Talos kubeconfig). k3d apply is
`just provision` after `k3d-up`. `cursor-mcp` stays hand-minted (needs a JWT in
local `.env`; see `docs/argocd-mcp-cursor.md`).

State: the JWT is sensitive in state. Prod/DR use the **Neon `pg` backend**
(`terraform/backend.tf`, `sslmode=require`); Neon encrypts storage at rest.
k3d uses **unencrypted local** `examples/complete/terraform.tfstate`
(gitignored).

There is **no `expires_in` / `renew_after`** on `argocd_account_token.backstage`.
The JWT does not expire until it is replaced or the account tokens are
revoked. Reloader will not roll Backstage on a clock; rotation is an explicit
`-replace` (runbook below).

Bootstrap (`just provision` / one apply after Helm Argo exists): (1)
`helm_release.argocd` (`wait = true`) writes `accounts.backstage` and RBAC;
(2) `argocd_account_token.backstage` `depends_on` that release, so
`InitClients` runs only after `argocd-server` is Ready; (3) Secret
`backstage-argocd` is created, then ConfigMap `backstage-argocd` (`depends_on`
the Secret) so Reloader `reloadOnCreate` does not restart on an empty-token
CM-first race; (4) Reloader restarts Backstage. DR does not set
`backstage_enabled`, so the token resource is absent and the provider never
calls `InitClients`.

**F12. Browser Argo URL (known limitation).** Backend **1.7.2** talks to Argo
only via `instances[].url` and stamps that onto `metadata.instance.url`
(`ArgoCDService`). Plugin **3.1.3** Deployment Summary/Lifecycle links use
that value (`metadata.instance.url ?? argocd.baseUrl`). The 1.7.2 JSON
schema marks `argocd.baseUrl` **`visibility: backend`**, so the frontend
config filter strips it. Setting ConfigMap `argocd.baseUrl` does not change
the href. No released npm version has `externalUrl` /
`externalBaseUrl` (PR
[#7668](https://github.com/backstage/community-plugins/pull/7668) closed
unmerged; issue
[#7478](https://github.com/backstage/community-plugins/issues/7478) closed
stale; proposed keys were `argocd.externalBaseUrl` /
`instances[].externalUrl`). **Rejected:** putting the Tailscale (MagicDNS) URL in
`instances[].url` — the backend would then call Argo via MagicDNS/TLS.
Revisit when a release adds `externalUrl`.

**k3d 2026-10-27** (`sha-a09e974`): entity `backstage` Summary linked to
`http://argocd-server.argocd.svc.cluster.local/applications/argocd/app-backstage`
(Synced / Healthy) with and without ConfigMap `baseUrl`. Git no longer
sets `baseUrl`; a live sandbox ConfigMap may still have it until the next
apply.

## Decision

1. **Packages:** `@backstage-community/plugin-argocd@3.1.3` default export in
   `packages/app/src/App.tsx`; `@backstage-community/plugin-argocd-backend@1.7.2`
   via `backend.add(...)`. No translations module. No `argocd.localDevelopment`.
2. **Local instance only:** name `local`, URL in F8 (in-cluster Service),
   token from env `ARGOCD_AUTH_TOKEN`. Skip the instance when the token
   resource is absent (F4). Do not set `argocd.baseUrl` (F12). Do not put
   the Tailscale (MagicDNS) URL in `instances[].url`.
3. **Argo account `backstage`:** `accounts.backstage = apiKey` and custom
   role `role:backstage` in `terraform/argocd.tf` (not `role:readonly`;
   The owner 2026-10-27). Policy (verified on k3d; plugin only calls
   `GET /api/v1/applications` and `GET /api/v1/applications/{name}` plus
   revision metadata under that app):

   ```
   p, role:backstage, applications, get, */*, allow
   g, backstage, role:backstage
   ```

   Verified (`argocd admin settings rbac can` + live API, k3d, image
   `sha-a09e974`): **allow** `applications get` (GET list 200, GET
   `app-atuin` 200). **deny** logs (GET 403), sync/create/action/exec
   (`rbac can` No; POST Application 403). `clusters` / `repositories` /
   `projects` `get`: `rbac can` No; list API returns **200 with
   `items: null`** (Argo empty-list, not a grant). Do not add those
   verbs unless a tab breaks.

   Denied: logs, secrets, exec, sync, action, applications
   create/update/delete.
   Terraform mints the JWT with `argocd_account_token.backstage` (F11) and
   writes Secret `backstage-argocd` (`ARGOCD_AUTH_TOKEN`) in `platform-apps`.
   No SOPS tfvar. Reloader secret list includes it; chart mounts the env
   var optionally.
4. **Catalog:** `argocd/app-name` + `argocd/instance-name: local` on Components
   `atuin`, `coder`, `pocket-id`, `backstage` only (F9). Never both
   `app-name` and `app-selector`.
5. **No Rollouts:** no extra `customResources` / `argoproj.io` RBAC (F5).
6. **Image:** `argocd/apps/backstage/values.yaml` pins **`sha-a09e974`**
   digest `sha256:f67c791af81a3e0c39fc0062737b6dfa1bf7e3eef5e9817b6929f18250f3a5dc`
   (`workflow_dispatch` run 40540026762). **`workflow_dispatch` is the
   primary image build path** by the owner's decision (2026-10-27: «Не прибирай
   workflow dispatch і залиш як основний варіант для збору docker image для
   backstage»). Restricting dispatch to trusted refs / environment protection
   is **accepted as an open risk** (owner, 2026-10-28: «приймаю цей ризик»);
   do not add a trusted-ref / environment restriction in this PR. Do not
   remove `workflow_dispatch`. See Q3.
7. **Remote Argo / DR:** later, with ADR-021 remotes.

## Alternatives considered

### Hand-minted JWT in a SOPS tfvar
Same as `cursor-mcp`. Extra toil each cluster; Secret only after a human
step. **Rejected** (owner, 2026-10-27: «Токен створити через terraform»).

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

### Roadie Argo CD plugin (`@roadiehq/backstage-plugin-argo-cd` 2.13.1 + backend 4.9.0)
Evaluated on the k3d sandbox (throwaway only; not this PR). `frontendUrl`
did produce the Tailscale (MagicDNS) application link. **Rejected:** Argo CD
tab blank under NFS (`Router` `path="/"` vs entity content); History card
not on Overview; write routes (`sync` / `createArgo` / delete) are session
authenticated but not gated by the Backstage permission framework; no
Deployment Lifecycle / Kubernetes-coupled view. Stay on community 3.1.3 /
1.7.2.

## Consequences

- The Backstage Argo JWT lives in Terraform state (Neon at rest for prod/DR;
  local file on k3d). It has no `expires_in` / `renew_after`. Rotate with
  `-replace` (addresses below) plus Reloader.
- Duplicate `@backstage/plugin-kubernetes-react`, `@backstage/ui`, and
  `@backstage/backend-defaults` in the yarn tree (F6; still a pin cost).
- `create-resources` is registered but must fail for `role:backstage`
  (applications get only; no create/sync).
- Catalog location is still `blob/master/catalog-info.yaml`; annotations
  appear on Backstage only after this PR is on the ref the catalog reads
  (usually master after merge).
- **Agents never apply prod.**

## Production apply order (owner) — apply-first

Agents do not run these steps. Image pin `sha-a09e974` is already on this
PR (`workflow_dispatch` run 40540026762). Do **not** apply master between
this apply and merge.

1. **Plan from the checkout of this PR** (not master). Export both
   `KUBECONFIG` and `KUBE_CONFIG_PATH` to the prod kubeconfig; the Argo
   provider will port-forward and log in as admin (F11). The plan must show
   **only** `helm_release.argocd` in-place (account `backstage` + RBAC) plus
   `argocd_account_token.backstage`, Secret `backstage-argocd`, and ConfigMap
   `backstage-argocd` (instance `local`).
2. **Apply that plan** from the same PR checkout. **No Backstage restart is
   expected until the merge rolls the new pod.** Master's live Deployment
   annotations do not list `backstage-argocd` (this PR adds them in
   `argocd/apps/backstage/values.yaml`); Reloader therefore does not watch
   the new Secret/ConfigMap before merge. The running image stays the
   previous pin. After the merge, Argo autoSync updates the Deployment
   (image `sha-a09e974` + Reloader annotation names) and Kubernetes
   recreates the pod (`strategy: Recreate`). Later Secret rotations restart
   via Reloader.
3. **Merge with a merge commit (not squash)** after the owner's separate «go»
   («мерджи»). That is the GitOps deploy of `sha-a09e974` via Argo autoSync.
4. **Rollback after merge** = revert the merge commit (Argo autoSync rolls
   the previous image pin). That does **not** un-apply Terraform. Master's
   `terraform/providers.tf` has **no** `argoproj-labs/argocd` provider
   (verified on `origin/master`; this PR adds `provider "argocd"` and
   `required_providers.argocd ~> 7.11`, lock **7.17.2**). If
   `argocd_account_token.backstage[0]` is still in state, a plan from
   master fails (`one of core,port_forward,... must be specified`) and
   destroys nothing. Use the same **targeted destroy from this PR
   checkout** as step 5, then apply master (or `terraform state rm` the
   token, then apply master).
5. **Rollback if the apply fails before merge:** do **not** apply master
   first. The owner runs this (not agents), from **this PR checkout**, with
   `KUBECONFIG` and `KUBE_CONFIG_PATH` set (F11; provider port-forwards to
   `argocd-server`). Prod is the `terraform/` root (no `module.k8s`
   prefix). `examples/complete/` uses `module.k8s.*`. Not `examples/disaster-recovery/`
   (no token).

   ```bash
   # terraform/ (prod)
   terraform destroy \
     -target=argocd_account_token.backstage[0] \
     -target=kubernetes_secret_v1.backstage_argocd[0] \
     -target=kubernetes_config_map_v1.backstage_argocd[0]

   # examples/complete/ only
   terraform destroy \
     -target=module.k8s.argocd_account_token.backstage[0] \
     -target=module.k8s.kubernetes_secret_v1.backstage_argocd[0] \
     -target=module.k8s.kubernetes_config_map_v1.backstage_argocd[0]
   ```

   Then apply **master**: `helm_release.argocd` in-place drops
   `accounts.backstage` and restores `policy.csv`. Alternative: from the
   PR checkout, `terraform state rm 'argocd_account_token.backstage[0]'`
   (wrappers: `module.k8s.argocd_account_token.backstage[0]`), then apply
   master — the kubernetes provider can destroy Secret/ConfigMap without
   the Argo provider; the JWT may remain on the Argo account until Helm
   removes `accounts.backstage`.

k3d: `just provision` after `k3d-up`. Token `depends_on` `helm_release.argocd`.
ConfigMap `depends_on` the Secret.

## Token rotation (runbook)

No `expires_in` / `renew_after`: the JWT never expires on its own. Replace
it when leaked or when rotating admin-adjacent secrets. Reloader rolls
Backstage after the Secret updates.

Prod (`terraform/` root; confirm with `terraform state list | grep argocd_account_token`):

```bash
terraform apply -replace='argocd_account_token.backstage[0]'
```

`examples/complete/` (module address). **Not `examples/disaster-recovery/`:** DR does not
enable Backstage, so there is no token resource (F11). Use the module
address only if DR later enables Backstage.

```bash
terraform apply -replace='module.k8s.argocd_account_token.backstage[0]'
```

Same kubeconfig split as F11: port-forward + admin login on every plan/apply.

## Open questions

1. Duplication (F6): Lifecycle rendered on k3d; keep the 3.1.3 / 1.7.2 pins.
   Revisit only if a community release aligns with Backstage 1.56 without
   the nested `plugin-kubernetes-react@0.5.23`.
2. Image bump: **done** — run 40540026762 published
   `ghcr.io/vymarkov/backstage:sha-a09e974` digest
   `sha256:f67c791af81a3e0c39fc0062737b6dfa1bf7e3eef5e9817b6929f18250f3a5dc`.
3. Restricting `workflow_dispatch` (trusted refs / environment protection):
   **accepted as an open risk** (owner, 2026-10-28: «приймаю цей ризик»).
   Dispatch stays the primary publish path. Anyone with write access to a
   branch can still dispatch and push a public `sha-<7>` tag. No trusted-ref
   or GitHub environment protection in this PR. ADR-018's matching follow-up
   is the same acceptance.
4. Custom Argo role: **done** — `role:backstage` with
   `applications, get, */*` only. `rbac can` denies logs / clusters /
   projects / repositories / sync / create / action / exec. POST
   Application 403. GET applications 200 on pin `sha-a09e974`.
5. Browser Argo URL: **known limitation** — Deployment Summary/Lifecycle
   links point to the in-cluster URL
   `http://argocd-server.argocd.svc.cluster.local` because plugin-argocd
   **3.1.3** / backend **1.7.2** take the link from `instances[].url`
   (`argocd.baseUrl` is backend-visibility in the backend schema and is
   stripped from frontend config; verified on the k3d sandbox). No
   released version has `externalUrl` (upstream PR
   [#7668](https://github.com/backstage/community-plugins/pull/7668) closed
   unmerged, issue
   [#7478](https://github.com/backstage/community-plugins/issues/7478)
   closed stale; proposed keys were `argocd.externalBaseUrl` /
   `instances[].externalUrl`). Revisit when a release adds it.
   **Rejected:** putting the Tailscale (MagicDNS) URL in `instances[].url`
   because the backend would call Argo via MagicDNS/TLS.
6. Distinct ConfigMap vs Secret names (`backstage-argocd` for both):
   **accepted** — Helm `extraAppConfig` + Reloader annotation lists would
   have to move together; not a trivial rename.

## Test plan

| Item | Status |
| --- | --- |
| Offline: `yarn why`; `yarn tsc`; `yarn build:backend`; `just backstage-check` | **Done** at image commit `a09e974`. Local `just backstage-check`. CI jobs on this PR: `build` and `publish` (workflow **Build Backstage image**; `publish` skipped on PRs) and `check-homepage` (workflow **Homepage checks**, which runs `./scripts/check-backstage.sh`). There is no CI job named `check-backstage`. |
| k3d: one `just provision` | **Accepted by the owner** (2026-10-28: «приймаю») as sufficient **on homelab-sandbox-101**. Evidence is on `8d3da45` (plus docs-only commits after it, including the `baseUrl` add/revert). Applied onto an existing sandbox, not a from-scratch cluster. Root Application field-manager conflict both times (kubectl client-side vs TF). |
| Secret present (values not printed) | **Done** on homelab-sandbox-101 at image **`sha-ad42fe7`** with **`role:readonly`**, before the RBAC narrowing ([comment 6448182096](https://github.com/vymarkov/k8s-homelab/pull/59#issuecomment-6448182096)). Not the `8d3da45` / `role:backstage` run. |
| Tabs (Lifecycle / Summary) | **Done** at `8d3da45` on `sha-a09e974` ([comment 6450206260](https://github.com/vymarkov/k8s-homelab/pull/59#issuecomment-6450206260)): atuin Synced/Healthy. |
| Lifecycle vs duplicate kubernetes-react | **Done** (F6; Lifecycle rendered on k3d, no `kubernetesApiRef` error). |
| `create-resources` / POST fail `role:backstage` | **Partial.** Live Argo `POST /api/v1/applications` 403 and `rbac can` denials: **done** at `8d3da45` ([comment 6449945592](https://github.com/vymarkov/k8s-homelab/pull/59#issuecomment-6449945592)). `create-resources` **via Backstage was not invoked** (unauthenticated 404). |
| Empty instance list when the token resource is absent | **Open.** Not re-run after the `role:backstage` change. |
| No prod/DR apply | **Done** (agents did not apply prod/DR). |
