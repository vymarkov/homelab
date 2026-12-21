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

- This checkout is Forgejo `origin/master` at `dcd758d`. Highest ADR on
  `master` is ADR-053. `docs/decisions/` has ADR-036 and ADR-038 and no
  ADR-037. Open PRs on Forgejo `vymarkov/homelab` and on the GitHub mirror:
  none, so **037 stays free and reserved**.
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

Leave Layer 3 as it is. Revisit after a Pocket ID v3 ADR.

- Cost: archived Trozz module, November ADR stays unimplemented, 037 stays
  Proposed.

Option rejected in ADR-006 and still rejected here: moving the Pocket ID
**workload** into Terraform or into the operator. The IdP stays Argo on
CNPG.

## Decision

No owner answers are recorded on Forgejo `vymarkov/homelab`. The November
Decision (operator `0.16.3`, new generated client ids, Pocket ID `v2.15.0`)
does not match this tree: the current operator requires Pocket ID v3, Layer
3 now has Vaultwarden, Forgejo, T3 relay, and pinned client ids, and ADR-052
changed Pocket ID's own Secret delivery.

This ADR stays **Proposed**. Implementation stays deferred. The recommended
path, if the owner wants GitOps clients, is **Option C**, and only after a
Pocket ID v3 upgrade is accepted. Until those answers exist, the live
decision remains ADR-006 Layer 3 (Option A).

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

## Consequences

Until the owner answers:

- Terraform Layer 3, `pocketid_oidc_enabled`, and the seed group stay.
- ADR-038's reservation note stays historically true and factually stale
  until a later docs edit.
- k8s-homelab PR 127 stays open.

If Option C is later accepted:

- Pocket ID v3 is a separate, irreversible upgrade with its own backup and
  rollback-by-restore.
- Client cutover changes Secret names or pins `spec.clientID` /
  `spec.secret.name` so Argo CD, Hermes, T3 relay, and Forgejo keep working.
- Client secrets can leave Terraform state. The operator then holds
  cluster-wide Secret write.
- ApplicationSet children still sync independently (ADR-006): client CRs
  can appear before CRDs and retry.
- A deleted client CR deletes the Pocket ID client (finalizer). Destroy
  needs a finalizer plan.
- LiteLLM OIDC, when implemented, would be another client on whichever
  path is live.

## Open questions for the owner

1. Which path should this lab take?
   - A: Keep Terraform Layer 3 on Pocket ID v2.15.0 — cost: second apply and
     secrets in state; rules out the operator for now.
   - B: Pin operator 0.16.x on Pocket ID v2 — cost: unsupported operator
     line; rules out operator 1.2.0 until a later upgrade.
   - C: Upgrade Pocket ID to v3, then operator 1.2.0 — cost: one-way IdP
     upgrade plus operator in the login path; rules out staying on v2.
   - D: Upgrade Pocket ID to v3 and keep Terraform with provider 3.x —
     cost: IdP upgrade without GitOps clients; rules out the operator.
   - Something else: owner's answer
   - Recommendation: **C**, after a dedicated Pocket ID v3 upgrade is
     accepted, because operator 1.2.0 refuses v2.15.0 and 0.16.x is a dead
     line. Do not start C until that upgrade ADR or amendment exists.

2. Is a v1alpha1 operator from one main maintainer, with cluster-wide
   Secret write, acceptable in the login path?
   - A: Yes, pin chart and image digests and read release notes on every
     bump — cost: supply-chain and RBAC risk remains.
   - B: No — cost: stay on Terraform (Option A or D).
   - Something else: owner's answer
   - Recommendation: **A** only if question 1 is C; otherwise **B**.

3. After a cutover, what happens to today's Terraform clients?
   - A: Pin `spec.clientID` to today's ids (`coder`, `argocd`, `t3-code`,
     …) and adopt or recreate with the same ids — cost: CR names and
     Pocket ID names must be planned so adoption does not grab the wrong
     object; keeps Argo CD Helm `clientID: argocd` and T3 audience
     `t3-code`.
   - B: Let Pocket ID generate new ids and update every consumer — cost:
     breaking login change; Immich (if still used) needs a manual paste.
   - C: `removed { destroy = true }` on the Terraform clients in the same
     apply that drops Layer 3 — cost: logins fail until the operator
     recreates clients; provider must stay for that apply.
   - Something else: owner's answer
   - Recommendation: **A**, because several consumers hard-code the client
     id.

4. Client secrets: operator-generated Kubernetes Secrets, or
   `spec.clientSecretRef` from an ExternalSecret / SopsSecret?
   - A: Operator-generated — cost: secret exists only in the cluster;
     rebuild creates new secrets unless clients are adopted.
   - B: `spec.clientSecretRef` from the ADR-052 secrets path — cost: one
     secret per confidential client in the private secrets repo; public
     clients stay secret-less.
   - Something else: owner's answer
   - Recommendation: **A** for in-cluster consumers that already read a
     Kubernetes Secret; **B** only if a consumer must survive cluster
     rebuild with the same secret (Immich).

5. Groups: keep today's names (`coder-users`, `argocd-admins`, …) so
   membership and the Argo CD RBAC claim stay, or rename for a clean start?
   - A: Keep names; leave `spec.users` unset so membership stays in the UI.
   - B: Rename groups and re-add members by hand.
   - C: Put usernames in `spec.users` in private consumer values.
   - Something else: owner's answer
   - Recommendation: **A**.

6. Secret names and keys: keep today's Secret names (`coder-oidc`,
   `forgejo-oidc` with keys `key`/`secret`, …) via `spec.secret.name` /
   `spec.secret.keys`, or switch consumers to `<client>-oidc-credentials`?
   - A: Keep today's names and keys — cost: extra CR fields; Reloader lists
     stay the same.
   - B: Move every consumer to operator default names — cost: values,
     Reloader annotations, and check scripts all change in one PR.
   - Something else: owner's answer
   - Recommendation: **A**.

7. OneTimeSecret `cookie_secret`: keep the Terraform `random_password`
   Secret, or move the cookie to the ADR-052 secrets path?
   - A: Keep Terraform `random_password` in its own Secret if
     `onetimesecret-oidc` is replaced.
   - B: Store the cookie in an ExternalSecret.
   - Something else: owner's answer
   - Recommendation: **A** (same value, smallest change).

8. Scheduled client-secret rotation (`clientSecretRotation` plus Reloader),
   or rotate by hand only?
   - A: Hand rotation only.
   - B: Enable operator rotation with overlap; Reloader already watches
     the confidential-client namespaces except `t3-relay` (public client).
   - Something else: owner's answer
   - Recommendation: **A** until Reloader coverage and overlap are proven
     on k3d.

9. Allow a fresh k3d cluster on the reused sandbox for a greenfield proof
   of the chosen path?
   - A: Yes, owner-approved recreate.
   - B: No; test only on the existing cluster.
   - Something else: owner's answer
   - Recommendation: **B** unless the owner asks for a recreate
     (`docs/agents/tailscale-certificates.md`).

## Test plan

Docs-only. No cluster change in this PR.

After the owner accepts a path, the implementation PR proves it on the
reused k3d sandbox (`testing-app-changes`), with Secret values redacted:

1. Pocket ID stays Healthy on the chosen version; DB URI remains one key.
2. Every enabled client and group exists; callbacks match Terraform locals.
3. Each consumer Secret has the keys that consumer reads; Reloader
   annotations list those Secrets.
4. Browser login for Argo CD and Coder through Pocket ID (Mailpit OTP on
   k3d).
5. `terraform plan` from `examples/complete` matches the chosen path
   (Layer 3 still present, or provider gone).
6. Rollback steps in the implementation PR restore login.

Stop if Pocket ID, Argo CD SSO, or the sandbox Git revision is wrong. Do
not recreate the cluster unless question 9 is answered yes.
