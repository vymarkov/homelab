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
- Agents never apply prod. Token mint is a human step, like `cursor-mcp`
  (`docs/argocd-mcp-cursor.md`).
- Offline first: no k3d provision/apply in the implement PR.

### Findings (checked 2026-10-27 from npm packages, not a live cluster)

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
permissions in ADR-021 F1). **Not runtime-tested in a browser.**

**F3. Backend.** `@backstage-community/plugin-argocd-backend@1.7.2` is a new
backend plugin: `backend.add(import('@backstage-community/plugin-argocd-backend'))`.
Config (schema `config.schema.json`): `argocd.appLocatorMethods[]` with
`type` + `instances[]` of `{name, url}` required; `token` optional
(`getOptionalString`). `argocd.localDevelopment` is **not** in the JSON schema;
`ArgoCDService` reads it with `getOptionalBoolean` and, if true, sets a global
undici agent with `rejectUnauthorized: false`. We do **not** set it. Plain
`http://` to in-cluster Argo is enough (`server.insecure`, Service port 80).

**F4. Empty token.** Listing an instance without a token falls back to default
username/password `admin`/`password` (`ArgoCDService` constructor) on session
login. That is unsafe and noisy. So Terraform writes ConfigMap
`backstage-argocd` always, with `instances: []` when `backstage_argocd_token`
is empty, and only adds instance `local` (token `${ARGOCD_AUTH_TOKEN}`) when the
tfvar is non-empty. Secret `backstage-argocd` is `count`-gated the same way.
Chart env `ARGOCD_AUTH_TOKEN` uses `secretKeyRef.optional: true`. A fresh
`just provision` without the token still starts Backstage.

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
succeed with the duplicate trees. Whether the Lifecycle tab actually resolves
the API at runtime is **not** verified (no k3d). Accepting the skew vs waiting
for a community release aligned with Backstage 1.56 is an open question.

**F7. Write action vs readonly role.** The backend registers Actions API action
`create-resources` (`readOnly: false`). Account `backstage` is `role:readonly`,
same as `cursor-mcp`. A create/sync call must fail with Argo RBAC (403). We do
not install Scaffolder. Read actions (`find-applications`, `get-application`,
…) are the intended path.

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

**F11. Rejected token mint via Terraform.** `argocd_account_token`
(argoproj-labs/argocd provider) needs tailnet reach at apply and stores a JWT
in state. Same reasons as `docs/argocd-mcp-cursor.md`.

## Decision

1. **Packages:** `@backstage-community/plugin-argocd@3.1.3` default export in
   `packages/app/src/App.tsx`; `@backstage-community/plugin-argocd-backend@1.7.2`
   via `backend.add(...)`. No translations module. No `argocd.localDevelopment`.
2. **Local instance only:** name `local`, URL in F8, token from env
   `ARGOCD_AUTH_TOKEN`. Skip instance when the tfvar is empty (F4).
3. **Argo account `backstage`:** `accounts.backstage = apiKey` and
   `g, backstage, role:readonly` in `terraform/argocd.tf`. Vitaly mints the JWT
   by hand (UI or `argocd account generate-token --account backstage`) into
   SOPS tfvar `backstage_argocd_token` (empty default). Terraform writes
   Secret `backstage-argocd` in `platform-apps` only when the token is
   non-empty. Reloader secret list includes it; chart mounts the env var
   optionally.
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

### `argocd_account_token` Terraform resource
Pros: no hand mint. Cons: apply must reach Argo on the tailnet; JWT in Neon
state. **Rejected** (F11).

### Anonymous Argo CD API
Would avoid a token. Homelab Argo is not anonymous; `role:readonly` on a
dedicated account is the existing MCP pattern. **Rejected.**

### Deployment Summary only (skip Lifecycle / skip kubernetes-react)
Smaller dependency surface, no 0.5.23 vs 0.6.1 duplicate. Loses the tab the
plugin is known for and that ADR-021 was meant to unlock. **Rejected** for now;
revisit if the duplicate ApiRef fails on k3d.

## Consequences

- One more hand-minted Argo JWT to rotate (open question 1).
- Duplicate `@backstage/plugin-kubernetes-react`, `@backstage/ui`, and
  `@backstage/backend-defaults` in the yarn tree (F6; open question 2).
- `create-resources` is registered but must fail for `role:readonly`.
- Catalog location is still `blob/master/catalog-info.yaml`; annotations
  appear on Backstage only after this PR is on the ref the catalog reads
  (usually master after merge).
- **Agents never apply prod.**

## Production apply order (Vitaly)

Agents do not run these steps.

1. Merge is **not** required first for TF, but the image pin on master still
   lacks the plugin until a publish + values bump. Practical order:
2. **Terraform apply on prod** from this PR (or master after merge): Argo CM
   account `backstage` + RBAC, ConfigMap `backstage-argocd`, optional Secret
   only after the token exists. Reloader restarts Backstage when those objects
   appear.
3. **Mint the token** as `backstage` (same UI/CLI as cursor-mcp). Put it in
   SOPS `terraform/terraform.enc.tfvars` as `backstage_argocd_token`. Apply
   again so Secret `backstage-argocd` is created. Reloader picks it up.
4. **`workflow_dispatch`** on `.github/workflows/backstage-image.yml` for the
   commit that contains the plugin source. Wait for
   `ghcr.io/vymarkov/backstage:sha-<7>`.
5. **Separate commit** (this PR or a follow-up): pin
   `argocd/apps/backstage/values.yaml` `tag` + `digest` to that image. Argo
   autoSync rolls the Deployment.
6. Do not merge until Vitaly says «мерджи».

k3d: later, only if Vitaly allows. `just provision` works with an empty token.

## Open questions

1. Is one more hand-minted Argo token acceptable toil (vs some other mint path)?
2. Accept the kubernetes-react / ui / backend-defaults duplication, or wait
   for a community plugin release aligned with Backstage 1.56?
3. Image bump needs a new `workflow_dispatch` publish of `sha-<7>` and a
   digest pin in `argocd/apps/backstage/values.yaml` (like #56). Not done in
   the implement commits.

## Test plan

Offline (this PR): `yarn why` on the three skewed packages; `yarn tsc`;
`yarn build:backend` (or repo build); `devbox run just backstage-check`.
No k3d, no apply, no prod/DR.

Later (Vitaly): token mint, tabs on annotated Components, Lifecycle without
Rollouts, `create-resources` fails readonly, empty-token start already
covered by TF `instances: []`.
