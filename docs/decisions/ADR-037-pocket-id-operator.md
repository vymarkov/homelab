# ADR-037: Pocket ID OIDC clients and groups via pocket-id-operator

- Status: Proposed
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
  - [ADR-047](ADR-047-litellm-gateway.md) (LiteLLM Admin UI OIDC is accepted
    and not yet in `terraform/pocketid-oidc.tf`)
  - [ADR-052](ADR-052-eso-sops-provider.md) (ESO + eso-sops-provider; Pocket ID
    DB URI and encryption key are ExternalSecrets)
  - [ADR-038](ADR-038-t3-relay-k3d.md) (number **037** stayed reserved for this
    decision)
  - ADR-055 (Pocket ID v2.15.0 → v3.3.0 upgrade; Proposed in
    [Forgejo PR #4](https://forgejo.tailc64409.ts.net/vymarkov/homelab/pulls/4)).
    Operator 1.2.0 depends on it.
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
the live tree and reopens the unanswered owner questions.

### Findings (checked 2026-12-21)

**Repo and Git**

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

Argo CD reads the client secret from Helm
`oidc.pocketid.clientSecret` (`terraform/argocd.tf`); `oidc.config` sets
`clientID: argocd`. Hermes reads `OIDC_CLIENT_ID=hermes` from Terraform
ConfigMap `hermes-config` (public client, no OIDC Secret). T3 relay
ConfigMap sets `OIDC_AUDIENCE=t3-code`. LiteLLM group `litellm-admins` and
client `litellm` are decided in ADR-047 and are **not** in the Terraform
tree yet. Immich is outside this module.

`examples/complete` enables by default: Coder, Backstage, OneTimeSecret,
Vaultwarden, Forgejo, Argo CD, Homepage, Pocket ID OIDC. Hermes and T3
relay stay off unless overridden.

**Reloader (ADR-015)**

`argocd/platform/reloader/values.yaml` watches namespaces `homepage`,
`platform-apps`, `atuin`, `coder`, `pocket-id`, `vaultwarden`. Workloads
already annotate the OIDC Secret they read (`coder-oidc`, `homepage-oidc`,
`backstage-oidc`, `onetimesecret-oidc`, `vaultwarden-oidc`,
`forgejo-oidc`). Reloader does **not** watch `t3-relay`. Hermes reloads
ConfigMap `hermes-config`.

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
  `PocketIDInstance`. November values key `instance.enabled` is gone
  (upgrade guide: use `pocket-id-instance.instance`).
- ClusterRole writes Secrets, Deployments, StatefulSets, PVCs, Services
  cluster-wide, plus the `pocketid.internal` CRDs and their finalizers.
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

The reused sandbox could not host this proof: `platform-pocket-id` was
`CrashLoopBackOff` on `v2.15.0`, and operator 1.2.0 refuses v2. The proof
ran on a disposable k3d cluster `pocketid-op-poc` (Pocket ID **v3.3.0**,
chart **1.2.0**, external `PocketIDInstance`). The sandbox, its Ingresses,
and its Pocket ID pin were left unchanged. The disposable cluster was
deleted after the evidence was collected. No Secret values are recorded
here.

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
v3 upgrade proposed in ADR-055
([Forgejo PR #4](https://forgejo.tailc64409.ts.net/vymarkov/homelab/pulls/4)).
ADR-055's owner answers are already recorded there (2026-12-21: backup is a
`pocketid` dump plus a CNPG Backup; `FILE_BACKEND=database`; prod pins
`argocd_code_revision` before merge). This ADR stays **Proposed** until
ADR-055 is accepted and live. Until then, ADR-006 Layer 3 (Option A) stays
the live path.

The implementation has **two plans** with the same end state:

1. **Existing prod (migration).** Terraform forgets clients and groups
   with `removed { destroy = false }`. The operator then adopts them with
   the same `spec.clientID` and group names. Login and group membership
   stay in place.
2. **Cluster from zero (greenfield).** The operator creates clients and
   groups. Client ids are pinned in the CRs (`argocd`, `coder`,
   `t3-code`, …), the same as today.

Choices that hold in both plans:

- Operator chart and image are pinned by digest. Each bump needs a read
  of the release notes. The cluster-wide Secret write risk is accepted.
- Client secrets are mixed. By default the operator generates them. A
  consumer outside the cluster, or one where the secret is pasted by
  hand (Immich), uses `spec.clientSecretRef` from the ADR-052 path.
- Group names stay the same. `spec.users` stays unset, so membership is
  managed in the Pocket ID UI.
- Secret names and keys stay the same (`coder-oidc`, `forgejo-oidc` with
  `key` / `secret`, …) through `spec.secret.name` and `spec.secret.keys`.
  Reloader lists do not change.
- OneTimeSecret `cookie_secret` moves to an ExternalSecret (ADR-052). In
  the prod plan the current value is copied first, so sessions stay.
- Client secrets are rotated by hand only. `clientSecretRotation` stays
  off.

House-style notes for a later implementation PR, **not** owner decisions:

- Operator install would be an Argo Helm app, chart pin `1.2.0`,
  `pocket-id-instance.instance.enabled: false`, logos off, metrics off,
  namespace `pocket-id-operator-system` (ADR-019: finalizer CRs).
- `PocketIDInstance` with `spec.external` would live in namespace
  `pocket-id` so `apiKeySecretRef` can read Secret `pocket-id-static-api`.
  `external.url` would be the HTTPS `APP_URL`. `external.apiUrl` would be
  `http://platform-pocket-id.pocket-id.svc:1411` (HTTP to the ClusterIP;
  clients keep the public HTTPS issuer).
- Pocket ID database stays one URI in `pocket-id-db`. The operator adds no
  database.
- Reloader: after any Secret rename, each rendered workload lists the new
  Secret name. Reloader already watches `coder`, `homepage`,
  `platform-apps`, `vaultwarden`, `pocket-id`. `t3-relay` is outside
  Reloader today.
- `examples/complete` keeps enabling the same apps; an operator path would
  drop the Layer 3 wait from `just provision` only after the owner accepts
  that cutover.
- An implementation must treat client `Ready=True` and the credentials
  Secret as the readiness signal. Argo CD sync of the CR is not that
  signal. Confidential consumers that already use a required
  `secretKeyRef` stay down until the Secret exists. Homepage already
  marks its OIDC keys `optional: true` and reloads `homepage-oidc`.
  Public clients Hermes and T3 Code know the client id before any Secret
  exists, so a login attempt can land in the restricted-and-empty window
  and fail closed.

## Consequences

Until ADR-055 (Pocket ID v3) is accepted and live:

- Terraform Layer 3, `pocketid_oidc_enabled`, and the seed group stay.
- ADR-038's reservation note stays historically true and factually stale
  until a later docs edit.
- k8s-homelab PR 127 stays open.

When Option C is implemented:

- Pocket ID v3 is a separate, irreversible upgrade with its own backup and
  rollback-by-restore.
- The cutover pins `spec.clientID` and `spec.secret.name` so Argo CD,
  Hermes, T3 relay, and Forgejo keep working.
- Pocket ID stores only a hash of each client secret. An adopted
  confidential client probably gets a new operator-generated secret once.
  The prod plan must prove this on k3d and list the consumers that
  restart.
- Client secrets can leave Terraform state. The operator then holds
  cluster-wide Secret write.
- ApplicationSet children still sync independently (ADR-006): client CRs
  can appear before CRDs and retry. Apply or sync of those CRs does not
  mean the Pocket ID group, client, group restriction, or consumer Secret
  already exist. The 2026-12-21 disposable-cluster PoC recorded that
  order.
- A deleted client CR deletes the Pocket ID client (finalizer). Destroy
  needs a finalizer plan.
- LiteLLM OIDC, when implemented, would be another client on whichever
  path is live.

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
   migration plan on the reused `homelab-sandbox`. The sandbox is not
   recreated.

Outside this ADR: ADR-055 (Pocket ID v3) has its owner answers and still
needs review and acceptance.

## Test plan

Docs-only. This PR changes no cluster that the lab uses.

Already recorded on 2026-12-21, on disposable k3d `pocketid-op-poc`
(Pocket ID v3.3.0, operator 1.2.0), not on `homelab-sandbox`:

1. Client CR applied before its group: apply returned; Pocket ID had no
   client; no Secret.
2. After the group appeared: Pocket ID client existed restricted with
   zero groups; Secret still absent.
3. Then the group was attached, the Secret appeared, and the client CR
   became Ready. On the earlier `poc-app` run, a required-`secretKeyRef`
   pod started only after Secret `poc-app-oidc` existed.

After the owner accepts a path, the implementation PR proves it on the
reused k3d sandbox (`testing-app-changes`), with Secret values redacted:

1. Pocket ID stays Healthy on the chosen version; DB URI remains one key.
2. Every enabled client and group exists; callbacks match Terraform locals.
3. Each consumer Secret has the keys that consumer reads; Reloader
   annotations list those Secrets.
4. If the path is the operator: a client CR applied before its group stays
   not Ready and creates no Pocket ID client; after the group is Ready the
   client is restricted to that group and the Secret exists. Evidence
   records CR Ready, Secret presence, and redacted IdP group membership.
5. Browser login for Argo CD and Coder through Pocket ID (Mailpit OTP on
   k3d).
6. `terraform plan` from `examples/complete` matches the chosen path
   (Layer 3 still present, or provider gone).
7. Rollback steps in the implementation PR restore login.

Run the greenfield plan on a separate disposable k3d cluster and the
prod migration plan on the reused `homelab-sandbox` (owner answer 9).
The prod plan must also prove that adoption keeps the client ids and
group membership, and record which consumers restart on a new secret.

Stop if Pocket ID, Argo CD SSO, or the sandbox Git revision is wrong. Do
not recreate the sandbox. The disposable-cluster PoC does not upgrade
the sandbox IdP.
