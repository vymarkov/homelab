# ADR-036: Public Atuin via adyanth/cloudflare-operator (Tailscale stays)

- Status: Accepted (owner, 2026-11-17)
- Date: 2026-11-17
- Deciders: repository owner (owner decision 2026-11-17)
- Related:
  - [ADR-002](ADR-002-argocd-gitops-minimal-terraform.md) (Argo CD GitOps,
    minimal Terraform bootstrap)
  - [ADR-003](ADR-003-two-command-platform-bootstrap.md) (Terraform bootstrap;
    cloud APIs)
  - [ADR-005](ADR-005-sops-in-cluster.md) (SopsSecret for day-2 app secrets;
    bootstrap-secret exceptions)
  - [ADR-006](ADR-006-pocket-id-oidc-deploy-order.md) (Pocket ID; APP_URL)
  - [ADR-015](ADR-015-stakater-reloader.md) (Reloader; out of scope here —
    see Decision 10)
  - [ADR-019](ADR-019-shared-platform-namespaces.md) (namespace ownership)
  - [ADR-033](ADR-033-prefer-git-over-runtime-scripts.md) (committed Git /
    Terraform over runtime mutation)
  - [ADR-035](ADR-035-argo-cluster-parameters.md) (ApplicationSet values
    filled by Terraform; open PR #113)
  - Design: [2026-11-17-cloudflare-operator-atuin-public-design.md](../superpowers/specs/2026-11-17-cloudflare-operator-atuin-public-design.md)
  - Earlier removal of the Linkding Cloudflare Tunnel:
    [2026-11-08-remove-cloudflare-linkding-design.md](../superpowers/specs/2026-11-08-remove-cloudflare-linkding-design.md)
- Numbering: ADR-031 is reserved by open PR #90; ADR-034 is referenced by
  PR #113 (public/private split, not yet in Git); ADR-035 is in open PR #113.
  This record is **036**. Implementation of the Argo values path depends on
  ADR-035 / PR #113 being on the target branch.

Implemented in PR #116 and verified on k3d with a real Cloudflare token. Two
findings from that run are part of this decision: a `TunnelBinding` subject
must name the Service (v0.14.0 ignores `spec.target`), and a public host
must be one label under the zone (`atuin-<env>.<zone>`), because free
Universal SSL does not cover `*.<sub>.<zone>`.

## Context

Private ingress is Tailscale (`ingressClassName: tailscale`). A 2026-11-08
change removed the previous public edge (Linkding plus a Terraform-owned
Cloudflare Tunnel and `cloudflared` Deployment). Owner decision 2026-11-17
is to expose **Atuin only** on a public hostname, while Pocket ID stays
Tailscale-only.

A Cloudflare Tunnel needs four parts: the tunnel itself, a `cloudflared`
Deployment with credentials, a routes table (cloudflared ingress, not a
Kubernetes Ingress), and a CNAME per host to `<tunnel-id>.cfargotunnel.com`.
There is no official Kubernetes Ingress controller. Two community options
were compared (see Alternatives).

`adyanth/cloudflare-operator` (Apache-2.0, **alpha**, unofficial) provides
`ClusterTunnel` / `Tunnel` / `TunnelBinding`. Each tunnel names its own
Secret in `spec.cloudflare.secret`. With no CRs the operator idles. The
official install is a Kustomize remote base from the Git tag. Upstream
`config/default` at `v0.14.0` enables a conversion webhook and cert-manager.
The webhook (`internal/webhook/v1alpha2/*` at commit `82772f50`) has no
validation or defaulting — only `v1alpha1` ↔ `v1alpha2` conversion.
Storage version for `ClusterTunnel` / `Tunnel` is `v1alpha2`;
`TunnelBinding` is `v1alpha1` only. Owner decision: do not install
cert-manager; disable the webhook with a custom Kustomize overlay;
write `ClusterTunnel` / `Tunnel` as `v1alpha2` and `TunnelBinding` as
`v1alpha1`.

Atuin (`ghcr.io/atuinsh/atuin:18.24.2` in `argocd/apps/atuin/values.yaml`
and `terraform/atuin.tf`) already has its own login. History is encrypted
on the client. Registration is a single boolean `ATUIN_OPEN_REGISTRATION`
(currently `"true"`); there is no email or username allow-list. The
register route is `POST /register` (`crates/atuin-server/src/router.rs`).
`atuin-server admin user create` exists only from `v18.24.3` and is not
used here.

Cloudflare proxies HTTP with a request-body limit of 100 MB on Free and
Pro (Business 200 MB, Enterprise 500 MB; over-limit responses are 413).
That is enough for Atuin. Docker registry, S3/Garage and Verdaccio are
not published through Cloudflare.

Cloudflare Custom Rules (WAF custom rules, ruleset phase
`http_request_firewall_custom`) exist on the Free plan, with a small
per-zone cap. One hostname-scoped rule fits. Confirm the account's
remaining rule slots in the implement PR (license / edition gate).

## Decision

**Deploy `adyanth/cloudflare-operator` v0.14.0 via Argo CD always, and
create the public Atuin edge only when a Cloudflare API token is passed
to Terraform.** Pocket ID stays Tailscale-only. This does not revive
Linkding or the old Terraform-owned tunnel + `cloudflared` Deployment.

1. **Operator, always on (native install, custom webhook overlay).**
   Argo CD Application (directory / Kustomize), `features.yaml` flag
   **enabled by default**. Pin the Git ref to tag `v0.14.0` (commit
   `82772f50`). Pin the controller image to the published
   `ghcr.io/adyanth/cloudflare-operator:0.14.0` (also tagged
   `sha-82772f5`). Do **not** use `docker.io/adyanth/cloudflare-operator`:
   Docker Hub still stops at `0.13.1`. Do **not** ship upstream's
   `controller:latest` placeholder from `config/manager`. The official
   install path is a Kustomize remote base
   (`github.com/adyanth/cloudflare-operator.git/config/default?ref=v0.14.0`).
   Because that base enables the webhook and cert-manager, this repo
   uses a **custom** overlay (re-check on every operator upgrade) that:
   - sets `ENABLE_WEBHOOKS=false` on the manager (honoured in
     `cmd/main.go`);
   - drops the `webhook` and `certmanager` components, including
     `manager_webhook_patch.yaml` (that patch mounts
     `secretName: webhook-server-cert`; leaving it in place without
     cert-manager crash-loops the manager);
   - removes `conversion.strategy: Webhook` from the `clustertunnels`
     CRD (upstream `config/crd/patches/webhook_in_clustertunnels.yaml`).
   Only loss: reading or writing `ClusterTunnel` / `Tunnel` as
   `v1alpha1`. Write those two kinds as `v1alpha2` only.
   `TunnelBinding` has no `v1alpha2` at this tag (storage is
   `v1alpha1`); write `TunnelBinding` as `v1alpha1`.

2. **Idle without a token (native).** The operator has no global token.
   Each `Tunnel` / `ClusterTunnel` names a Secret in
   `spec.cloudflare.secret` (default key `CLOUDFLARE_API_TOKEN`), read
   from the cluster-resource namespace (default
   `cloudflare-operator-system`). With no CRs the operator idles and
   stays Healthy. If a CR exists and the Secret is missing, the
   reconciler logs and returns an error, so controller-runtime requeues
   with backoff. Once the Secret and `ClusterTunnel` both exist, it
   reconciles without a restart.

3. **Token gating in Terraform (minimal bootstrap).** Variables:
   `cloudflare_api_token` (sensitive, default `null`),
   `cloudflare_account_id`, `public_domain`, and
   `atuin_public_subdomain` (default `"atuin"`). When the token is set
   (non-null and non-empty), Terraform:
   - creates `Secret/cloudflare-secrets` in
     `cloudflare-operator-system` with key `CLOUDFLARE_API_TOKEN`;
   - creates a Cloudflare custom WAF rule that blocks `POST /register`
     on the public host (see 5);
   - extends the ADR-035 ApplicationSet git-generator `values` (JSON6902
     `replace` on `Application/root`, same path as `baseDomain` /
     `tsSuffix` in PR #113) with a flag plus the non-secret public
     parameters (`cloudflarePublicEnabled`, `publicDomain`,
     `atuinPublicSubdomain`, `cloudflareAccountId`). Git defaults keep
     the flag `"false"` and the strings empty. That flag is what creates
     the `ClusterTunnel` and Atuin `TunnelBinding`. Do not patch a
     `features.yaml` list index (fragile if the list is reordered).
   When the token is unset, the Secret, WAF rule, and public-edge
   values are not created (the operator namespace still is — Decision
   11). The operator Application still syncs. The Cloudflare provider block still has to
   configure (Terraform cannot count a provider). Use a non-functional
   placeholder token only for provider configuration, and never create
   Cloudflare or Secret resources unless the real variable is set.
   When the token is set, `cloudflare_account_id` and `public_domain`
   must be non-empty (precondition). Look the zone up from
   `public_domain`; do not add a `cloudflare_zone_id` variable.

4. **Bootstrap Secret, not SopsSecret.** The API token is a cloud-API
   credential that Terraform must also use (WAF rule, zone lookup), in
   the same class as Tailscale OAuth (ADR-002 / ADR-003) and the age
   private key (ADR-005). It is per-cluster, supplied at apply, and is
   not a day-2 app password. A Git `SopsSecret` cannot feed the
   Terraform Cloudflare provider. The in-cluster Secret is therefore a
   documented ADR-005 **bootstrap-secret exception**, created by
   Terraform, never inlined into Helm values, never committed in
   plaintext. Prod: the token lives in that cluster's encrypted tfvars.
   `examples/complete`: leave the token unset (no new `examples/*`
   `variable` blocks; no dummy tunnel). The token will also be in
   Terraform state, like other bootstrap secrets; `sensitive = true`
   masks display only.

5. **Atuin on two hosts.** The Tailscale Ingress
   `atuin{{ .Values.global.tsSuffix }}.{{ .Values.global.baseDomain }}`
   stays; `ATUIN_OPEN_REGISTRATION` stays `"true"` there. The public
   host is `${atuin_public_subdomain}.${public_domain}`, reached through
   the tunnel. The operator creates the proxied CNAME (native).
   `TunnelBinding` target is the Atuin ClusterIP Service in namespace
   `atuin` (confirm the Service name when rendering `app-atuin`; do not
   guess it in this ADR). One `ClusterTunnel` for the public zone;
   further public apps would add `TunnelBinding`s, not a second tunnel.

6. **Public-host protection: WAF only, no Access.** The operator has no WAF
   or ruleset CRD (only `Tunnel`, `ClusterTunnel`, `TunnelBinding`,
   `AccessTunnel`; it calls tunnel and DNS APIs only), so Terraform (cloudflare
   provider) creates a custom WAF rule, only when the token is set, that
   blocks `POST /register` on the public host. Tailnet membership is the
   sign-up allow-list: new accounts are created on the Tailscale host.
   Cloudflare Access is not used: Atuin already has its own login, the
   history is client-side encrypted, and the `atuin` CLI cannot complete
   an Access browser login (a service token plus extra headers would be
   custom and poorly supported). The same API token used by the operator
   needs one extra scope for this rule (not in the operator's docs):
   Zone WAF / custom rules (or Zone Rulesets) edit, on that zone. Also
   required, from the operator docs: Account > Cloudflare Tunnel > Edit,
   Account > Account Settings > Read, Zone > DNS > Edit, scoped to the
   specific account and zone. API Key (global) is not used.

7. **Pocket ID stays Tailscale-only.** Passkeys / WebAuthn and
   `APP_URL` are bound to one relying-party domain. Putting Pocket ID
   on a second public host would break that binding. Putting Cloudflare
   Access in front of Pocket ID would be circular (Access would need an
   IdP). Evaluated and rejected. OIDC in front of public Atuin was also
   evaluated and rejected: Atuin has its own login, the CLI cannot do a
   Pocket ID browser flow, and making Pocket ID public was rejected in
   this same decision.

8. **Body limit and what is not published.** The 100 MB Free/Pro
   Cloudflare request-body limit is accepted for Atuin. Docker registry,
   S3/Garage and Verdaccio stay off the public edge.

9. **No NetworkPolicy for `cloudflared`.** Ingress targets are defined
   only by `TunnelBinding`. A future hardening pass may add a
   NetworkPolicy; it is not in this change.

10. **Reloader (ADR-015) is out of scope.** The operator does not mount
    the API token Secret; it reads the Secret during reconcile. The
    `cloudflared` Deployment is created and restarted by the operator
    itself when routes change. No workload we ship in this change mounts
    that Secret or a related ConfigMap.

11. **Namespace.** Keep the operator's native namespace
    `cloudflare-operator-system`. Terraform always creates it (the
    operator is always deployed, and Terraform must be able to write the
    token Secret on the same apply that first sets the token). The
    operator Application sets `createNamespace: "false"`. This is the
    AGENTS.md exception for a namespace Terraform writes into before
    Argo syncs.

12. **Validation.** k3d on a private `homelab-sandbox` worker: operator
    Application Healthy with no token, no `ClusterTunnel`, no crashloop.
    The real tunnel is verified by the owner with a real token. Prod and
    live Cloudflare apply stay owner-only.

## Alternatives considered

- **STRRL/cloudflare-tunnel-ingress-controller.** Uses
  `ingressClassName` and looks more like an Ingress controller. Rejected
  (owner decision): unofficial as well, and the chosen operator's
  `TunnelBinding` plus per-tunnel Secret matches "idle until a token
  and CRs exist" without a global controller token.
- **Install cert-manager and leave the webhook on.** Would keep
  `v1alpha1` conversion with no extra validation. Rejected (owner
  decision): cert-manager is otherwise unused; the webhook adds no
  validation or defaulting at `v0.14.0`.
- **Atuin `admin user create` (from v18.24.3) and close registration
  everywhere.** Rejected (owner decision): registration stays open on
  the Tailscale host; the public host is blocked by WAF.
- **Cloudflare Access (or Access with a service token) in front of
  Atuin.** Rejected: CLI cannot do the browser login; service-token
  headers would be custom.
- **NetworkPolicy around `cloudflared`.** Rejected for this change
  (owner decision); left as future hardening.
- **Reviving `terraform/cloudflare-tunnel.tf` and a Terraform-owned
  `cloudflared` Deployment.** Rejected: the operator owns the tunnel,
  DNS CNAMEs and `cloudflared`. Terraform only bootstraps the token
  Secret, the WAF rule, and the Argo values flag.

## Consequences

- **Public Atuin is optional per cluster.** A cluster with no token
  looks like today, plus an idle operator. Setting the token and
  applying Terraform turns the public edge on; unsetting it and
  applying is a **destroy of that edge** (Secret, WAF rule, flag off,
  then the operator finalizer deletes the Cloudflare tunnel and DNS).
  Review the plan. Owner-only on prod.
- **Alpha operator.** Upstream may change CRDs, default Kustomize, or
  image location. The webhook-disable overlay and the image pin are
  **custom** and must be re-checked on every upgrade.
- **Route-change blip (native).** `TunnelBinding` updates the
  `cloudflared` ConfigMap and restarts the Deployment. In-flight
  requests on that replica drop briefly.
- **Cloudflare sees TLS-terminated traffic.** The public client TLS
  session ends at Cloudflare; `cloudflared` talks to the in-cluster
  Service over HTTP. History payloads are still client-side encrypted.
  Registration, login, and metadata are visible to Cloudflare.
- **Existing DNS records.** The operator defaults to
  `--overwrite-unmanaged-dns=false`. If the public hostname already has
  a record the operator did not create, CNAME creation will fail until
  that record is removed (or the flag is knowingly changed). Prefer
  deleting the leftover record rather than turning overwrite on.
- **Token in Terraform state.** Same residual risk as other bootstrap
  secrets. Restrict state backend access; do not print values.
- **ADR-035 dependency.** The values path does not exist on `master`
  until PR #113 merges. This ADR may land first; the implement PR must
  not invent a second parameter-passing mechanism.
- **Live docs.** The implement PR should add a one-line pointer in
  ADR-002 / ADR-003 inventories that public DNS/WAF for Atuin is
  Terraform and the tunnel is this operator — not a rewrite of those
  accepted ADRs.

## Implementation outline

See the design spec for the file list, Terraform risk controls, and the
k3d checks. In short: an Argo Kustomize overlay for the operator;
token-gated `ClusterTunnel` (`v1alpha2`) and `TunnelBinding` (`v1alpha1`)
fed by ApplicationSet `global.*` values (app-template `extraObjects`,
or a dedicated Application if the project rejects cluster-scoped
resources); Terraform variables, Secret, WAF ruleset, provider,
namespace, and an ADR-035 values patch; examples left token-unset; no
cluster apply in the docs PR.
