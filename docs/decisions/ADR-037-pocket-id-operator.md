# ADR-037: Pocket ID OIDC clients and groups via pocket-id-operator

- Status: Accepted (owner, 2026-12-23)
- Date: 2026-12-21
- Deciders: owner
- Related:
  - [ADR-002](ADR-002-argocd-gitops-minimal-terraform.md) (day-2 apps on Argo CD,
    minimal Terraform)
  - [ADR-005](ADR-005-sops-in-cluster.md) (SOPS path; Layer 3 OIDC Secrets are a
    documented Terraform exception)
  - [ADR-006](ADR-006-pocket-id-oidc-deploy-order.md) (Pocket ID IdP, Layer 3
    Terraform clients)
  - [ADR-012](ADR-012-argocd-pocket-id-oidc.md) (Argo CD login; client id
    `argocd` is written into Helm values)
  - [ADR-015](ADR-015-stakater-reloader.md) (Reloader annotations on every
    Secret and ConfigMap a workload reads)
  - [ADR-019](ADR-019-shared-platform-namespaces.md) (operators with
    finalizer-bearing CRs get their own namespace; `platform-apps` is shared)
  - [ADR-028](ADR-028-onetimesecret.md) (oauth2-proxy sidecar; Secret
    `onetimesecret-oidc` also holds `cookie_secret`)
  - [ADR-034](ADR-034-public-homelab-repo.md) (this public repo; consumers keep
    private values)
  - [ADR-035](ADR-035-argo-cluster-parameters.md) (`baseDomain` / `tsSuffix`)
  - [ADR-039](ADR-039-t3-relay-main-module.md) (public client id `t3-code`)
  - [ADR-041](ADR-041-bitwarden-vaultwarden.md) (Vaultwarden OIDC Secret)
  - [ADR-043](ADR-043-forgejo-deploy.md) (Forgejo OIDC Secret keys `key` /
    `secret`)
  - [ADR-047](ADR-047-litellm-gateway.md) (LiteLLM Admin UI OIDC; group
    `litellm-admins`, client `litellm`, Secret `litellm-oidc` in
    `terraform/pocketid-oidc.tf` since 2026-12-22)
  - [ADR-052](ADR-052-eso-sops-provider.md) (ESO + eso-sops-provider; Pocket ID
    DB URI and encryption key are ExternalSecrets)
  - [ADR-038](ADR-038-t3-relay-k3d.md) (number **037** stayed reserved for this
    decision)
  - ADR-055 (Pocket ID v2.15.0 → v3.3.0 upgrade; accepted by the owner
    2026-12-22, merged to `master` via
    [Forgejo PR #4](https://forgejo.tailc64409.ts.net/vymarkov/homelab/pulls/4)).
    Operator 1.2.0 depends on it. The v3 implementation is merged as
    [Forgejo PR #7](https://forgejo.tailc64409.ts.net/vymarkov/homelab/pulls/7)
    (merge `07093d3`, release v0.7.0). Pocket ID v3 is in the repo, not yet
    live on prod.
- Source draft: GitHub
  [k8s-homelab PR 127](https://github.com/vymarkov/k8s-homelab/pull/127)
  (`docs/pocket-id-operator-adr-037`, commit `0eba8df`, 2026-11-21). That PR
  is stale. Canonical Git is Forgejo `vymarkov/homelab`. This rewrite does
  not close that PR.

## Context

OIDC clients and groups are still Terraform Layer 3 (ADR-006): a second apply
with `pocketid_oidc_enabled`, provider `trozz/pocketid`, and
`terraform/pocketid-oidc.tf` plus the T3 relay client in
`terraform/t3-relay.tf`. Client secrets for confidential apps land in
Terraform state and in Terraform-seeded Kubernetes Secrets (ADR-005
exceptions). The November draft proposed replacing that path with
`aclerici38/pocket-id-operator` while Pocket ID was `v2.15.0` and the
operator was `v0.16.3`. Both of those pins have moved. This rewrite records
the live tree and the owner answers of 2026-12-21.

### Findings (checked 2026-12-21, review facts 2026-12-22, repo state 2026-12-23)

**Repo and Git**

- Refreshed 2026-12-23 against Forgejo `origin/master` **`ade2009`**
  (release v0.7.0). ADR-055 is Accepted and merged (PR #4). Its v3
  implementation is merged as Forgejo PR #7 (merge `07093d3`). Pocket ID v3
  runs on prod (read-only check 2026-12-23: Deployment image pinned by digest
  `v3.3.0`, pod Ready, Argo CD Synced/Healthy). The owner accepted this ADR on
  2026-12-23. The operator is not installed yet.

- This checkout started from Forgejo `origin/master` at `dcd758d`. Highest
  ADR on `master` is ADR-053. `docs/decisions/` has ADR-036 and ADR-038 and
  no ADR-037. This PR holds **037**. The GitHub mirror had no open PR for
  that number when the rewrite started.
- Canonical remote: `https://forgejo.tailc64409.ts.net/vymarkov/homelab.git`.
  GitHub `vymarkov/homelab` is the mirror. Argo CD ApplicationSets in Git
  still name `https://github.com/vymarkov/homelab.git`.
- ADR-038 still says ADR-037 is reserved by k8s-homelab PR 127.

**Pocket ID in this lab**

- Image pin: `ghcr.io/pocket-id/pocket-id:v2.15.0` in
  `argocd/apps/pocket-id/values.yaml`. Chart: bjw-s `app-template` `4.6.2`.
  Workload: Argo app `platform-pocket-id`, namespace `pocket-id`, wave **5**.
  Database: shared CNPG, one URI in Secret `pocket-id-db` key
  `DB_CONNECTION_STRING` (ExternalSecret, ADR-052). Reloader on the Pocket ID
  controller lists `pocket-id-db`, `pocket-id-encryption`,
  `pocket-id-static-api`, ConfigMaps `pocket-id-public` and `pocket-id-smtp`.
- Terraform owns namespace `pocket-id`, ConfigMap `pocket-id-public`
  (`APP_URL` = `https://pocket-id${ts_suffix}.${base_domain}`), Tailscale
  Ingress, and Secret `pocket-id-static-api` (`STATIC_API_KEY` from
  `var.pocketid_api_token`). Service `platform-pocket-id:1411`.
- Latest upstream Pocket ID: **v3.3.0** (2026-12-20). Upgrade from v2 is
  one-way except by restoring a backup
  ([Upgrade to v3](https://pocket-id.org/docs/setup/upgrade-to-v3)). v3
  refuses plain `http://` callbacks except localhost / loopback. Lab HTTP
  callbacks today: Argo CD CLI `http://localhost:8085/auth/callback`, T3
  relay `http://127.0.0.1:34338/callback`. First v3 start downloads an
  upgrade tool; the v3 image wants a writable cache path. v3 also turns
  admin email login codes off unless that setting is enabled; k3d UI checks
  use Mailpit OTP (`docs/testing/ui-checks.md`).

**Terraform Layer 3 today**

Provider: `trozz/pocketid` `~> 2.4.2` (`terraform/providers.tf`). The Trozz
GitHub repo is an archive. Official provider is `pocket-id/pocketid`
**3.1.0** on registry.terraform.io (published 2026-12-16). Provider **3.x
works with Pocket ID v3**; Pocket ID v2 stays on provider **2.x**
([provider README](https://github.com/pocket-id/terraform-provider-pocketid)).
`examples/complete` sets `pocketid_oidc_enabled` from a wrapper variable
(default `true`). Module default is `false`. `just provision` still stages
applies with `pocketid_oidc_enabled=false` until Pocket ID is Healthy
(`examples/justfile.common`).

Layer 3 apply is synchronous. Terraform waits until Pocket ID has the
groups and clients, and until the Terraform-seeded Secrets exist. The seed
group `immich-users` is created first; every other group `depends_on` it
because Pocket ID **v2** creates a synthetic `STATIC_API_KEY` user on the
first authenticated call, and parallel first creates return HTTP 401
(`terraform/pocketid-oidc.tf`). Each client sets
`allowed_user_groups = [<group>.id]`. Each confidential-app Secret has
`depends_on` on its client. Group membership is not managed in Terraform.
Pocket ID **v3** authenticates `STATIC_API_KEY` without that synthetic
user ([v3.0.0](https://github.com/pocket-id/pocket-id/releases/tag/v3.0.0),
commit `40b648d`), so the v2 401 race is not a v3 constraint.

Groups (each non-seed group `depends_on` `pocketid_group.immich_users`):

| Group | Gate |
| --- | --- |
| `immich-users` | `pocketid_oidc_enabled` (seed group; Immich client removed from state, ADR-034) |
| `coder-users` | `pocketid_oidc_enabled` |
| `argocd-admins` | `pocketid_oidc_enabled && argocd_enabled` |
| `homepage-users` | `pocketid_oidc_enabled` |
| `backstage-users` | `pocketid_oidc_enabled && backstage_enabled` |
| `onetimesecret-users` | `pocketid_oidc_enabled && onetimesecret_enabled` |
| `vaultwarden-users` | `pocketid_oidc_enabled && vaultwarden_enabled` |
| `forgejo-users` | `pocketid_oidc_enabled && forgejo_enabled` |
| `hermes-users` | `pocketid_oidc_enabled && hermes_agent_enabled` |
| `t3-relay-users` | `t3_relay_enabled && pocketid_oidc_enabled` |
| `litellm-admins` | `pocketid_oidc_enabled && litellm_enabled` |

Clients (`client_id` is pinned in Terraform):

| Client id | Name | Public | PKCE | Callback (from Terraform locals) |
| --- | --- | --- | --- | --- |
| `coder` | Coder | no | yes | `{coder URL}/api/v2/users/oidc/callback` |
| `argocd` | Argo CD | no | yes | `{argocd URL}/auth/callback`, `http://localhost:8085/auth/callback` |
| `homepage` | Homepage | no | yes | `{homepage URL}/api/auth/callback/homepage-oidc` |
| `backstage` | Backstage | no | yes | `{backstage URL}/api/auth/oidc/handler/frame` |
| `onetimesecret` | OneTimeSecret | no | yes | `{onetimesecret URL}/oauth2/callback` |
| `vaultwarden` | Vaultwarden | no | yes | `{vaultwarden URL}/identity/connect/oidc-signin` |
| `forgejo` | Forgejo | no | **no** | `{forgejo URL}/user/oauth2/pocket-id/callback` |
| `litellm` | LiteLLM | no | **no** | `{litellm URL}/sso/callback` |
| `hermes` | Hermes | **yes** | yes | `{hermes dashboard URL}/auth/callback` |
| `t3-code` | T3 Code | **yes** | yes | `t3code://app/oidc/callback`, `http://127.0.0.1:34338/callback`, `t3code://oidc` |

Terraform-seeded OIDC Secrets (ADR-005 exceptions,
[secret-exceptions.md](../agents/secret-exceptions.md)):

| Secret | Namespace | Keys | Consumer |
| --- | --- | --- | --- |
| `coder-oidc` | `coder` | `client_id`, `client_secret` | Coder Helm |
| `homepage-oidc` | `homepage` | `client_id`, `client_secret` | Homepage Deployment |
| `backstage-oidc` | `platform-apps` | `client_id`, `client_secret` | Backstage |
| `onetimesecret-oidc` | `platform-apps` | `client_id`, `client_secret`, `cookie_secret` | oauth2-proxy sidecar |
| `vaultwarden-oidc` | `vaultwarden` | `client_id`, `client_secret` | Vaultwarden |
| `forgejo-oidc` | `platform-apps` | `key`, `secret` | Forgejo chart `gitea.oauth[0].existingSecret` |
| `litellm-oidc` | `platform-apps` | `client_id`, `client_secret` | LiteLLM generic SSO |

Argo CD reads the client secret from Helm
`oidc.pocketid.clientSecret` (`terraform/argocd.tf`); `oidc.config` sets
`clientID: argocd`. Hermes reads `OIDC_CLIENT_ID=hermes` from Terraform
ConfigMap `hermes-config` (public client, no OIDC Secret). T3 relay
ConfigMap sets `OIDC_AUDIENCE=t3-code`. LiteLLM (ADR-047) reads
`litellm-oidc`. Immich is outside this module.

`examples/complete` enables by default: Coder, Backstage, OneTimeSecret,
Vaultwarden, Forgejo, LiteLLM, Argo CD, Homepage, Pocket ID OIDC. Hermes and T3
relay stay off unless overridden.

**Reloader (ADR-015)**

`argocd/platform/reloader/values.yaml` watches namespaces `homepage`,
`platform-apps`, `atuin`, `coder`, `pocket-id`, `vaultwarden`. Workloads
already annotate the OIDC Secret they read (`coder-oidc`, `homepage-oidc`,
`backstage-oidc`, `onetimesecret-oidc`, `vaultwarden-oidc`,
`forgejo-oidc`, `litellm-oidc`). Reloader does **not** watch `t3-relay`.
Hermes reloads ConfigMap `hermes-config`.

**pocket-id-operator**

- Project: [aclerici38/pocket-id-operator](https://github.com/aclerici38/pocket-id-operator),
  Apache-2.0, 72 stars on 2026-12-21, one main maintainer. README still
  says large parts of the code were AI-generated.
- Latest: **v1.2.0** / chart **1.2.0** (2026-12-20), image
  `ghcr.io/aclerici38/pocket-id-operator:v1.2.0@sha256:6cab901f266bfe08de36e6df565bb23331015af5c9346b62992b3c8844918f74`,
  chart digest `sha256:a28686608190020d3d27f81a4db222e181ec6bb7005bab3a4383c663dea1735a`.
  CRDs remain `pocketid.internal/v1alpha1`.
- Supported Pocket ID: **`>=v3.0.0, <v4.0.0`**. The operator exits if the
  instance is outside that range. Pocket ID v2 needs operator **`<=v0.16.2`**
  ([README](https://github.com/aclerici38/pocket-id-operator)). Chart
  `0.16.3` still exists (digest
  `sha256:ff6d96cdd8d7990e62d0d24c8930e96b02b111e98193ce67a3a08cb8792feccf`)
  and is the pin the November draft used; current README support for v2
  stops at `v0.16.2`.
- `helm template` of chart 1.2.0 with defaults: ServiceAccount, ClusterRole,
  ClusterRoleBinding, leader-election Role/RoleBinding, Deployment. Parent
  values set `pocket-id-instance.instance.enabled: false`, so the chart
  does **not** render a `PocketIDInstance` unless that flag is turned on.
  `--set pocket-id-instance.instance.enabled=true` renders one
  `PocketIDInstance`. November values key `instance.enabled` is replaced
  by `pocket-id-instance.instance`; `instance.enabled: false` is still
  accepted (upgrade guide).
- ClusterRole gets, lists, watches, writes and deletes Secrets, and manages
  Deployments, StatefulSets, PVCs, Services, HTTPRoutes and PDBs
  cluster-wide, plus the `pocketid.internal` CRDs and their finalizers
  (`templates/rbac/manager-role.yaml`).
- External instance: `PocketIDInstance.spec.external.url` (issuer) and
  optional `apiUrl` (in-cluster API, e.g.
  `http://platform-pocket-id.pocket-id.svc:1411`). Auth is
  `apiKeySecretRef` **or** `clientCredentials`. `apiKeySecretRef` is a
  namespaced `SecretKeySelector` with **no namespace field**, so the Secret
  must sit in the same namespace as the `PocketIDInstance`.
- Client Secret defaults: name `<cr-name>-oidc-credentials`, keys
  `client_id` / `client_secret`. `spec.secret.keys` can rename those keys
  (needed for Forgejo `key` / `secret`). `spec.secret.name` can keep
  today's Secret names. `spec.clientID` can pin today's client ids
  (`argocd`, `t3-code`, `hermes`, …).
- Chart default `operator.autoGenerateLogos: true` fetches icons from
  `cdn.jsdelivr.net`.
- Group and client creation is a reconcile loop, not an apply barrier.
  Source at tag `v1.2.0`: `PocketIDUserGroup` and `PocketIDOIDCClient` are
  separate controllers. Each runs one worker; the two kinds run in
  parallel (`cmd/main.go`). A failed reconcile requeues after **15s**;
  after create or adopt the next pass is **~100ms**
  (`internal/controller/common/constants.go`). Dependents wait until
  `PocketIDInstance` is Ready **and** `status.version` is known
  (`ValidateInstanceReady`, `InstanceVersionBlocked`). An external
  instance becomes Ready only after an authenticated
  `GET /api/version/current`.
- Group reconcile waits for the instance, then creates or adopts the
  Pocket ID group by exact name. If `spec.users` is unset, membership is
  left alone. The group–client join table is written only by the OIDC
  client controller. A group may stay `Ready=False` with reason
  `WaitingForOIDCClients`; `UserGroupUsable` still lets a client read
  that group's id (`internal/controller/helpers/references.go`).
- Client reconcile does **not** create the Pocket ID client until every
  `spec.allowedUserGroups` CR is usable and has `status.groupID`. Create
  then sends `isGroupRestricted` and **no** allowed-group list: the
  create body has no group field (`oidcClientCreate`). The next reconcile
  writes the groups, then sets restriction, then writes the credentials
  Secret. `Ready=True` only after that Secret reconcile. A new Pocket ID
  client with restriction on and no groups lets nobody sign in
  ([Connect an app](https://pocket-id.org/docs/setup/connect-an-app)).
- Applying a CR only stores desired state. Kubernetes, Argo CD sync of
  the CR, and `kubectl apply` do not wait for the Pocket ID object or
  the Secret.

**PoC of that async order (2026-12-21)**

The reused sandbox on 2026-12-21 could not host this proof:
`platform-pocket-id` was `CrashLoopBackOff` on `v2.15.0`, and operator
1.2.0 refuses v2. The proof ran on a disposable k3d cluster
`pocketid-op-poc` (Pocket ID **v3.3.0**, chart **1.2.0**, external
`PocketIDInstance`). The sandbox, its Ingresses, and its Pocket ID pin
were left unchanged. On 2026-12-22 the host k3d `homelab-sandbox` (env
105) turned out to be an orphan (its tailnet names belong to DevPod
`homelab-sandbox-105`), and its `pocketid` database was reset with owner
approval; the working sandbox for implementation is
`homelab-sandbox-103` (`vymarkov/homelab` master, ESO in place, Pocket ID
healthy on `v2.15.0`). The disposable cluster was deleted after the
evidence was collected. No Secret values are recorded here.

Observed order for client `poc-app-3` applied **before** group
`poc-users-3`:

1. `kubectl apply` of the client returned at once. The CR was
   `Ready=False`. Pocket ID answered `404` for that client id. No
   credentials Secret existed.
2. After the group CR appeared, Pocket ID had the client with
   `isGroupRestricted=true` and **0** allowed groups. The Secret still
   did not exist.
3. The next operator pass attached the group, wrote the Secret, and set
   the client `Ready=True`. On that empty cluster the gap from group
   apply to client Ready was about **0.6s**.
4. On the earlier `poc-app` run, a pod with a required `secretKeyRef` on
   Secret `poc-app-oidc` stayed `CreateContainerConfigError` /
   `secret not found` until the Secret existed, then started.

A simultaneous apply of group and client reached the same end state:
restricted client, one allowed group, Secret present, both CRs Ready.
The intermediate restricted-and-empty window was shorter than the first
poll of that run; the client-before-group run is the one that captured
it.

Edition: Pocket ID, the operator, and the Terraform provider used here are
the open-source editions. No paid tier is required.

## Options

### A. Keep Terraform Layer 3 on Pocket ID v2.15.0

Keep `trozz/pocketid` `~> 2.4.2` (still on the Terraform registry) or move
the source to a 2.x `pocket-id/pocketid` line that still supports Pocket ID
v2.

- Cost: second apply, MagicDNS wait, client secrets in Terraform state, the
  401 seed-group race, provider 2.x is the old API line.
- Leaves GitOps of clients unsolved. Matches the live IdP pin.

### B. Operator 0.16.x against Pocket ID v2.15.0

November plan, frozen on the last v2 operator line.

- Cost: that line is outside current operator support (`<=v0.16.2` for v2;
  0.16.3 was the November pin). No v3 features, no current chart values.
- Avoids a Pocket ID major upgrade.

### C. Upgrade Pocket ID to v3, then adopt operator 1.2.0

IdP stays Argo `platform-pocket-id`. Operator manages clients and groups on
that external instance. Terraform stops creating clients.

- Cost: one-way Pocket ID upgrade (backup, cache path, v3 env, possible
  Mailpit/admin login-code change), then a breaking or pinned-id client
  cutover, plus a cluster-scoped operator in the login path.
- Current operator and current Pocket ID line.

### D. Upgrade Pocket ID to v3 and keep Terraform

Switch the provider to `pocket-id/pocketid` `~> 3.1` after the IdP is on v3.

- Cost: same IdP upgrade as C, without adding the operator. Layer 3 stays.
- Official provider, still a second apply and secrets in state.

### E. Defer

Leave Layer 3 as it is. Revisit after ADR-055 (Pocket ID v3).

- Cost: archived Trozz module, November ADR stays unimplemented, 037 stays
  Proposed.

Option rejected in ADR-006 and still rejected here: moving the Pocket ID
**workload** into Terraform or into the operator. The IdP stays Argo on
CNPG.

## Decision

Owner answers were recorded on 2026-12-21 (see
[Owner answers](#owner-answers-2026-12-21)). The November Decision
(operator `0.16.3`, new generated client ids, Pocket ID `v2.15.0`) is
replaced.

The chosen path is **Option C**: Pocket ID moves to v3, then operator
1.2.0 manages OIDC clients and groups. The operator path depends on the
v3 upgrade in ADR-055
([Forgejo PR #4](https://forgejo.tailc64409.ts.net/vymarkov/homelab/pulls/4)).
ADR-055's owner answers are already recorded there (2026-12-21: backup is a
`pocketid` dump plus a CNPG Backup; `FILE_BACKEND=database`; prod pins
`argocd_code_revision` before merge). This ADR stays **Proposed** until
ADR-055 is merged (PR #4, implemented in PR #7) and Pocket ID v3 is live on
prod. The owner accepted this ADR on 2026-12-23. Until the operator
implementation PR is merged, ADR-006 Layer 3 (Option A) stays the live path.

The implementation has **two plans** with the same end state:

1. **Existing prod (migration).** Terraform forgets clients and groups
   with `removed { destroy = false }`. The operator then adopts them with
   the same `spec.clientID` and group names. Login and group membership
   stay in place.
2. **Cluster from zero (greenfield).** The operator creates clients and
   groups. Client ids are pinned in the CRs (`argocd`, `coder`,
   `t3-code`, …), the same as today.

Choices that hold in both plans:

- Operator image is pinned by digest; the chart is pinned by version only
  (owner answer 10). Each bump needs a read of the release notes. The
  cluster-wide Secret access risk is accepted (full scope in
  Consequences).
- Client secrets are mixed. By default the operator generates them. A
  consumer outside the cluster, or one where the secret is pasted by
  hand (Immich), uses `spec.clientSecretRef` from the ADR-052 path.
- Group names stay the same. `spec.users` stays unset, so membership is
  managed in the Pocket ID UI.
- Secret names and keys stay the same (`coder-oidc`, `forgejo-oidc` with
  `key` / `secret`, …) through `spec.secret.name` and `spec.secret.keys`.
  Argo CD gains Secret `argocd-oidc`; OneTimeSecret gains
  `onetimesecret-cookie` in its Reloader list.
- OneTimeSecret `cookie_secret` moves to an ExternalSecret (ADR-052). In
  the prod plan the current value is copied first, so sessions stay.
- Client secrets are rotated by hand only. `clientSecretRotation` stays
  off.

**Where the CRs live** (house style, from the review of 2026-12-22)

- The operator writes each credentials Secret in the namespace of its
  client CR (`internal/controller/oidcclient/controller.go` at v1.2.0), so
  every client CR lives in its consumer's namespace. The upstream
  `pocket-id-instance` subchart renders into one namespace only, so it is
  not used.
- One local chart `helm/charts/pocket-id-clients`, one Argo row with
  `clusterParams: "true"`, as `helm/charts/cloudflare-public-edge` does.
  `global.baseDomain` and `global.tsSuffix` build the same callback URLs as
  the Terraform locals. Each client and group is gated by the app's own
  `enabled` value, replacing the `var.pocketid_oidc_enabled &&
  var.<app>_enabled` gates (issue #109).
- `PocketIDInstance` (`spec.external`) and the group CRs live in
  `pocket-id`; clients reference groups across namespaces through
  `allowedUserGroups[].namespace`.

| Client | CR namespace | Group | Secret (keys) |
| --- | --- | --- | --- |
| `coder` | `coder` | `coder-users` | `coder-oidc` (`client_id`, `client_secret`) |
| `argocd` | `argocd` | `argocd-admins` | `argocd-oidc` (`client_secret`), new |
| `homepage` | `homepage` | `homepage-users` | `homepage-oidc` (`client_id`, `client_secret`) |
| `backstage` | `platform-apps` | `backstage-users` | `backstage-oidc` (`client_id`, `client_secret`) |
| `onetimesecret` | `platform-apps` | `onetimesecret-users` | `onetimesecret-oidc` (`client_id`, `client_secret`) |
| `vaultwarden` | `vaultwarden` | `vaultwarden-users` | `vaultwarden-oidc` (`client_id`, `client_secret`) |
| `forgejo` | `platform-apps` | `forgejo-users` | `forgejo-oidc` (`key`, `secret`) |
| `litellm` | `platform-apps` | `litellm-admins` | `litellm-oidc` (`client_id`, `client_secret`) |
| `hermes` | `platform-apps` | `hermes-users` | none: `spec.secret.enabled: false` |
| `t3-code` | `t3-relay` | `t3-relay-users` | none: `spec.secret.enabled: false` |

- Each CR carries every field Terraform sets today, including Argo CD
  `logoutCallbackURLs` and group friendly names: adoption overwrites every
  managed field, and an unset list becomes empty.
- Client and group CRs carry `argocd.argoproj.io/sync-options:
  Prune=false,Delete=false` from their first sync, as
  `argocd/bootstrap/namespaces.yaml` does. Removing a CR from Git then
  does not run the finalizer that deletes the client or group in Pocket
  ID. A direct `kubectl delete` or a namespace delete still does.
- The CR row syncs with an explicit `retry` and
  `SkipDryRunOnMissingResource=true`; Argo CD stops after five failed
  retries for one revision, so a sync that gave up needs a manual sync.
  Order: CRDs `Established` → operator up and `PocketIDInstance` Ready →
  groups and clients Ready with their Secrets → consumers.

**Secrets on adoption** (operator v1.2.0 source and upstream e2e test
`test/e2e/oidcclient_secret_rotation_test.go`)

- A Secret that already exists, carries label
  `managed-by: pocket-id-operator`, has no other controller owner, and
  holds the current value under the key `spec.secret.keys` names: the
  operator keeps that exact value.
- Same Secret without the label: `SecretConflict`, CR not Ready, nothing
  generated or revoked.
- No Secret, or the configured key is missing or empty: the operator
  generates a new secret and deletes the client's other secrets in Pocket
  ID. That breaks the consumer still holding the old one.
- So every CR names its Secret's real keys (Forgejo: `clientID: key`,
  `clientSecret: secret`), and during prod adoption sets
  `spec.secret.storeClientSecret: false`, which carries an existing value
  but never generates one. It goes back to `true` after login is proven.
- The operator replaces the whole `Secret.data` and adds keys
  (`issuer_url`, `token_url`, …). Reloader hashes the whole Secret, so each
  confidential consumer restarts once.
- With `clientSecretRotation` off, the operator still regenerates a
  generated secret that is missing or unrecognised. That is recovery, not
  rotation; rotation stays by hand (owner answer 8).
- Immich uses `spec.clientSecretRef` to its own ESO Secret in the CR
  namespace. The first sync sends that value to Pocket ID and deletes the
  client's other secrets, so the ESO value must equal the one pasted into
  Immich before the CR exists; `status.clientSecretSourceVersion` proves
  which version was applied.

**Argo CD**

Today Helm gets the secret straight from
`pocketid_client.argocd[0].client_secret` (`terraform/argocd.tf`), with a
precondition on it; no Secret exists. Without one, adoption would generate
a new secret and revoke the working one. So: Secret `argocd-oidc` in
`argocd` with labels `app.kubernetes.io/part-of: argocd` and
`managed-by: pocket-id-operator`, `oidc.config` reads
`$argocd-oidc:client_secret`, the Helm key and the precondition go. Argo CD
re-reads that Secret itself (`argocd` is outside Reloader). If the Secret is
missing, Argo CD logs a warning and SSO fails; the local `admin` login
(ADR-012) stays the way in.

**OneTimeSecret cookie** (owner answer 7)

The operator would drop `cookie_secret` from `onetimesecret-oidc`. Order:
ExternalSecret `onetimesecret-cookie` (prod: today's value; greenfield: a
new random value in the secrets repo) is ready → `OAUTH2_PROXY_COOKIE_SECRET`
reads it and the Deployment Reloader annotation adds `onetimesecret-cookie`
(`argocd/apps/onetimesecret/values.yaml`) → an existing session survives a
restart → only then the `onetimesecret` client CR.

**Prod cutover** (plan 1)

1. Before merge, prod pins `argocd_code_revision` (as in ADR-055). Merge
   changes nothing in prod.
2. Encrypted copies of the Terraform state and a `pocketid` dump; list
   each client's secrets and fields in Pocket ID.
3. Terraform apply: label the seven `kubernetes_secret_v1.*_oidc` Secrets
   with `managed-by: pocket-id-operator`, create `argocd-oidc` with today's
   value, move Argo CD to `$argocd-oidc:client_secret`. Login still works.
4. Terraform apply: `removed { destroy = false }` for every
   `pocketid_client`, `pocketid_group` and those Secrets; the Pocket ID
   provider leaves the root module.
5. Bump `argocd_code_revision`: the operator adopts. Each client CR is
   Ready, the secret hash in each Secret is unchanged, and a real login
   (OIDC code exchange) works for every consumer.
6. `storeClientSecret` back to `true`.

**Rollback**

- Before step 5: revert steps 3–4 in Terraform; nothing changed in Pocket
  ID.
- After step 5, keeping clients: scale the operator to 0. Clients and
  Secrets stay; login keeps working; only changes stop.
- After step 5, leaving the operator: stop auto-sync for the CR row;
  delete `PocketIDInstance` first, so client and group finalizers release
  without calling the IdP (`internal/controller/common/base_reconciler.go`);
  stop the operator; remove `ownerReferences` from the Secrets so they
  survive; delete the CRs; restore the saved state. If a secret changed,
  the saved state is stale and `terraform import` does not return a
  secret: recreate that client in Terraform and update its consumer.

**Destroy** (greenfield teardown): client CRs → group CRs → then
`PocketIDInstance`, operator and CRDs, all while the IdP is up. If the IdP
is already gone, delete `PocketIDInstance` first, as in rollback.

**Other**

- `PocketIDInstance` with `spec.external` lives in `pocket-id`, so
  `apiKeySecretRef` reads `pocket-id-static-api`. `external.url` is the
  HTTPS `APP_URL`; `external.apiUrl` is
  `http://platform-pocket-id.pocket-id.svc:1411` (HTTP inside the cluster;
  clients keep the HTTPS issuer). It uses `STATIC_API_KEY`, which has every
  admin scope, because Terraform already holds it; `clientCredentials` with
  narrower scopes is a later hardening step.
- Operator install: Argo Helm row, chart `1.2.0`,
  `pocket-id-instance.instance.enabled: false`, logos off, metrics off,
  namespace `pocket-id-operator-system`. The image is pinned by digest in
  the chart's own values; the render is checked. The chart is pinned by
  version `1.2.0` only, with no digest check (owner answer 10).
- Pocket ID database stays one URI in `pocket-id-db`; the operator adds no
  database.
- Readiness signal for consumers is client `Ready=True` plus its Secret,
  not Argo sync of the CR. Confidential consumers with a required
  `secretKeyRef` wait for the Secret. Homepage keeps `optional: true`.
  Public clients Hermes and T3 Code can hit the restricted-and-empty window
  on greenfield and fail closed.
- `examples/complete` keeps enabling the same apps; `just provision` drops
  the Layer 3 wait.

## Consequences

Until the operator implementation PR is merged (Pocket ID v3 is live on prod
since 2026-12-23):

- Terraform Layer 3, `pocketid_oidc_enabled`, and the seed group stay.
- ADR-038's reservation note stays historically true and factually stale
  until a later docs edit.
- k8s-homelab PR 127 stays open (its public link answers 404 without
  login; status unconfirmed).

When Option C is implemented:

- Pocket ID v3 is a separate, irreversible upgrade (ADR-055).
- Client secrets leave Terraform state. Adopted clients keep their secret
  value; each confidential consumer restarts once for the added keys.
- The operator's ClusterRole can get, list, watch and delete **every**
  Secret in the cluster (including the age key and `argocd-secret`) and
  manage Deployments, StatefulSets, PVCs, Services, HTTPRoutes and PDBs
  (`charts/pocket-id-operator/templates/rbac/manager-role.yaml` at v1.2.0).
  Its own namespace does not narrow that. Like ESO in ADR-052, it is an
  operator with cluster-wide Secret access, not an ADR-019 shared
  namespace. `docs/agents/secret-exceptions.md` gains the operator as the
  source of the OIDC Secrets, and anything that can mount Secrets in
  `platform-apps` can read the four there.
- Operator down: existing clients and logins keep working; changes stop.
  IdP down: CRs go not Ready and deletions wait. A Pocket ID v4 makes the
  operator refuse the instance.
- A deleted client CR deletes the Pocket ID client unless the instance was
  deleted first; `Prune=false,Delete=false` covers only Git removal.
- LiteLLM OIDC is one more client CR (`litellm`).

## Owner answers (2026-12-21)

1. Path: **C**. Pocket ID v3 first, through its own ADR (now ADR-055),
   then operator 1.2.0.
2. Operator in the login path: **yes**, with chart and image digests
   pinned and release notes read on every bump.
3. Today's Terraform clients: **two plans**.
   - Prod: `removed { destroy = false }`, then the operator adopts with
     the same ids.
   - Greenfield: ids pinned in the CRs, the same as today.
4. Client secrets: **mixed**. Operator-generated by default;
   `spec.clientSecretRef` from ADR-052 for consumers outside the cluster
   or with a hand-pasted secret (Immich).
5. Groups: **same names, members in the UI**. `spec.users` unset.
6. Secret names and keys: **keep today's** through `spec.secret.name` /
   `spec.secret.keys`.
7. OneTimeSecret `cookie_secret`: **ExternalSecret** (ADR-052).
8. Client-secret rotation: **by hand only**.
9. Test clusters: **greenfield on a separate disposable k3d**; the prod
   migration plan on the reused `homelab-sandbox-103`. The sandbox is not
   recreated.
10. (2026-12-22, after review) Operator chart: **version only, no digest
    check**. The ApplicationSet Helm row takes a version, and the repo
    avoids `oci://` sources. This narrows answer 2 to the image digest.

Outside this ADR: ADR-055 (Pocket ID v3) was accepted on 2026-12-22 and
merged to `master`. Its implementation is merged as Forgejo PR #7 (v0.7.0).
Pocket ID v3 is live on prod, and the owner accepted this ADR on 2026-12-23.

## Test plan

Docs-only. This PR changes no cluster that the lab uses.

Already recorded on 2026-12-21, on disposable k3d `pocketid-op-poc`
(Pocket ID v3.3.0, operator 1.2.0), not on `homelab-sandbox`: the host
k3d `homelab-sandbox` (env 105) was later found to be an orphan, and its
`pocketid` database was reset with owner approval on 2026-12-22. The
working sandbox is `homelab-sandbox-103`.

1. Client CR applied before its group: apply returned; Pocket ID had no
   client; no Secret.
2. After the group appeared: Pocket ID client existed restricted with
   zero groups; Secret still absent.
3. Then the group was attached, the Secret appeared, and the client CR
   became Ready. On the earlier `poc-app` run, a required-`secretKeyRef`
   pod started only after Secret `poc-app-oidc` existed.

The implementation PR, after ADR-055 and this ADR are accepted, proves
both plans with Secret values redacted. Migration runs on the reused
`homelab-sandbox-103`; greenfield on a separate disposable k3d with its own
kube context, state and `.env` (owner answer 9). The implementation PR
commits `docs/rollouts/ADR-037-pocket-id-operator.md` and adds a **Rollout
plan** section to its description (`writing-an-adr` step 5, gated since
PR #6).

1. Pocket ID healthy on v3; DB URI remains one key.
2. Before and after adoption: client ids, allowed groups, membership,
   group friendly names and claims, callback and logout URLs, PKCE and
   client type are equal; each Secret's secret hash is unchanged.
3. A real browser login (OIDC code exchange) works for every enabled
   consumer, including Argo CD browser and CLI login and logout; a user
   outside the allowed group is refused.
4. OneTimeSecret: a session opened before the cookie move survives the
   restart.
5. Each consumer Secret has the keys that consumer reads; Reloader
   annotations list them; each confidential consumer restarted once.
6. Greenfield: CR before CRD recovers; a client CR before its group stays
   not Ready; Argo CD before `argocd-oidc` exists keeps the local admin
   login; all clients end Ready.
7. Operator scaled to 0: existing logins still work.
8. Rollback rehearsal after step 5 of the prod cutover, both variants;
   greenfield teardown finishes without stuck finalizers.
9. `terraform plan` from `examples/complete` shows no `pocketid_*` and no
   Pocket ID provider.

Stop if Pocket ID, Argo CD SSO, or the `homelab-sandbox-103` Git revision
is wrong. Do not recreate the sandbox. After merge, point
`homelab-sandbox-103` back at `master`.

## Amendment (2026-12-23): what the implementation found

The implementation PR proved both plans on `homelab-sandbox-103` and a disposable
k3d cluster (rollout plan:
[docs/rollouts/ADR-037-pocket-id-operator.md](../rollouts/ADR-037-pocket-id-operator.md)).
Six things differ from the Decision text above; the Decision is otherwise
unchanged.

1. **The provider stays one release.** Terraform refuses to plan a forgotten
   object without its provider configuration
   (`Provider configuration not present`, even with `removed { destroy = false }`).
   `terraform/providers.tf` keeps `pocketid` declared with a placeholder
   configuration that is never called; a later release drops it with the
   `removed` blocks. Test plan item 9 becomes "no `pocketid_*` resource and no
   call to Pocket ID".
2. **Gate for the central client list.** The central chart cannot read each
   app's Argo CD `enabled`, and a CR needs its app's namespace, so Terraform
   computes its list from each app's own `var.<app>_enabled` (issue #109) and
   passes it through the ApplicationSet as `global.pocketIdClients`. Since
   item 6 the list holds only Argo CD, Homepage, LiteLLM and Hermes.
3. **`storeClientSecret: false` is one module input.** Step 5 of the prod
   cutover sets `pocketid_adopt_existing_secrets = true`; the ApplicationSet
   passes it to every client CR (`global.pocketIdStoreClientSecret`, and for
   app-template apps a `rawResources` override, because a templated boolean in
   `rawResources` renders as a string). Step 6 removes it.
4. **Rollback order.** The client and group CRs are deleted while the operator
   still runs (after the `PocketIDInstance` is gone and the Secrets lost their
   owner references); with the operator stopped first their finalizers hang.
   Resuming Argo CD with the rows still on re-adopts everything.

5. **No OIDC switch** (owner, 2026-12-24: Pocket ID is common to and required by
   the whole platform). Variable `pocketid_oidc_enabled` is removed. Both operator
   rows are `enabled: "true"` in `features.yaml` (idle without CRs, like the
   Cloudflare operator, ADR-036) and Argo CD SSO is always configured. The
   `disaster-recovery-test` profile turns them off with Pocket ID. A deployment
   that pins an older code revision sees no new rows. The `examples/` wrappers
   lose the variable too.
6. **CRs live with their app** (owner, 2026-12-24), replacing "one local chart"
   in "Where the CRs live". Coder (`extraTemplates`), Backstage and Forgejo
   (`extraDeploy`), OneTimeSecret, Vaultwarden and T3 relay (app-template
   `rawResources`) carry their group and client CR in their own values, in their
   own namespace; their rows set `waitForCrds`, and the three non-app-template
   rows set `clusterParams` so they get `global.*`. Forgejo's backup layer keeps
   the two CR items because Helm replaces lists across value files. The central
   chart keeps the `PocketIDInstance` and the clients whose chart cannot carry
   one: Argo CD (a Terraform release; the CRDs arrive after it) and Homepage
   (kustomize manifests with an ESO mirror, no templating). LiteLLM first
   stayed here too (`extraResources` is not templated), then moved into a
   local wrapper chart (`helm/charts/litellm`: the official litellm-helm chart
   vendored as its child; the parent templates its CRs from the cluster
   parameters). Hermes moved into the roster ApplicationSet's `templatePatch`
   (the roster already interpolates the per-cluster callback URL in go-template,
   so the CRs ride the same `extraResources` list as the API Ingress).
   `scripts/check-pocket-id-clients.sh` renders every pinned chart and checks
   each CR.

Not proven on the sandbox: LiteLLM (its Tailscale host would cost a certificate;
proven on the disposable cluster), Hermes and T3 Code as live logins (public
clients, off on the sandbox), and Argo CD with a missing `argocd-oidc`. Restoring
the encrypted Terraform state in the rollback was rehearsed on 2026-12-24; it
also needs a `helm rollback` of Argo CD, because the Helm provider compares with
state, not with the live release.
