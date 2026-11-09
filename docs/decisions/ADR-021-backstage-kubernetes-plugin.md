# ADR-021: Backstage Kubernetes plugin (local cluster now, any-to-any over the tailnet later)

- Status: Proposed
- Date: 2026-10-25
- Deciders: Vitaly Markov
- Related: ADR-018 (Backstage, removed the Kubernetes plugin), ADR-019 (shared `platform-apps`
  namespace rules), ADR-015 (Reloader), ADR-020 (Headlamp read-only viewer SA; separate draft,
  not in the repo yet). Follow-up: [ADR-022](ADR-022-backstage-argocd-plugin.md)
  (Argo CD community plugin; Proposed, local instance only).

## Context

Backstage 1.56.0 runs in `platform-apps` (ADR-018, ADR-019). It uses the new frontend system
(`app.packages: all` feature discovery) and the new backend system. The catalog holds one
Component (`k8s-homelab`) and one User. ADR-018 removed the Kubernetes plugin, and
`argocd/apps/backstage/values.yaml` sets `automountServiceAccountToken: false` because "Backstage
does not call the Kubernetes API".

This ADR covers `@backstage/plugin-kubernetes` + `@backstage/plugin-kubernetes-backend`: a
read-only "Kubernetes" tab with pods, deployments and logs on catalog entities.

Requirements (Vitaly, 2026-10-25):
1. **Now:** no remote clusters. **But the ability must be left in**: Vitaly will test with several
   k3d clusters.
2. **Every cluster runs its own Backstage**, and every Backstage must be able to reach every other
   cluster (any-to-any / full mesh).
3. **Reach is over the tailnet** (`tailc64409.ts.net`).

| Env | Root | Lifetime | In scope |
|---|---|---|---|
| prod | Talos, `admin@homelab-talos` (ADR-019; flannel) | permanent | yes |
| k3d | `examples/complete/` (local state), one cluster per checkout | while the worker is up | yes (test bed, several clusters) |
| DR | `examples/disaster-recovery/` | ephemeral: `k8s-dr-test-<run_id>`, ≤30 min, then destroyed | **no** (see F9) |

Other constraints:
- ADR-019 §3: own ServiceAccount, `automountServiceAccountToken: false` "unless the app calls the
  Kubernetes API"; no Role that can read Secrets except Stakater Reloader in `platform-apps`
  (Vitaly 2026-10-25 «Так, робимо виключення для reloader»; 2026-10-26
  «Даю дозвіл на всі три питання»: accept chart 2.2.18 Role as rendered,
  including in `homepage` and `reloader`; see ADR-015 Decision 6); names
  `<app>` / `<app>-*`; NetworkPolicy behind `network_policies_enabled`
  (ingress only, egress open).
- Secrets for Backstage are Terraform `kubernetes_secret_v1` named `backstage-*`, like
  `backstage-github`. Values come from SOPS tfvars and are never printed.
- `just destroy` must keep working: no `prevent_destroy`, no `terraform state rm`. Test on k3d
  only via `just provision`, never `just destroy` / `just k3d-down`.

### Findings (researched 2026-10-25)

**F1. New frontend and backend systems on 1.56.x: supported.**
- Tag `v1.56.0`: `plugin-kubernetes` `0.12.24`, `kubernetes-backend` `0.21.12`,
  `kubernetes-react` `0.6.1` (also npm `latest`).
- `@backstage/plugin-kubernetes@0.12.24` `exports["./alpha"]` is a `@backstage/FrontendPlugin`,
  so discovery picks it up. `entity-content:kubernetes/kubernetes` shows on entities with
  `backstage.io/kubernetes-id` **or** `backstage.io/kubernetes-label-selector`.
- Its deps match our app's (`frontend-plugin-api ^0.18.2`, `core-components ^0.18.15`).
- Backend: `createBackendPlugin({ pluginId: "kubernetes" })`, installed with
  `backend.add(import('@backstage/plugin-kubernetes-backend'))`. With `permission.enabled: false`
  all `kubernetesPermissions` are allowed.

**F2. Auth paths in the backend** (`kubernetes-backend@0.21.12`, `dist/`).
- Local, in-cluster: docs: "If a cluster has `authProvider: serviceAccount` and the
  `serviceAccountToken` field is omitted, Backstage will ignore the configured URL and certificate
  data, instead attempting to access the Kubernetes API via an in-cluster client."
  `auth/ServiceAccountStrategy.cjs.js` then runs `kc.loadFromCluster()` and reads the projected
  token file on every `getCredential`, so rotation needs no restart.
  `service/KubernetesConnection.cjs.js` uses in-cluster mode only when there is no token and
  `/var/run/secrets/kubernetes.io/serviceaccount/ca.crt` exists.
- Remote: with `serviceAccountToken` set, the strategy returns it as the bearer token, and
  `fetchArgs` uses `clusterDetails.url` with `ca = bufferFromFileOrString(caFile, caData) ?? undefined`
  and `rejectUnauthorized: !skipTLSVerify`. **No `caData` means Node's default CA bundle.**
- `ConfigClusterLocator`: `name` and `url` are required (`getString`); `title`, `caData`,
  `caFile`, `skipTLSVerify`, `skipMetricsLookup` are optional.

**F3. RBAC and annotations.** Documented ClusterRole `backstage-read-only` (pods, pods/log,
configmaps, services, deployments, replicasets, HPAs, ingresses, statefulsets, limitranges,
resourcequotas, daemonsets, jobs, cronjobs; `metrics.k8s.io` pods). Secrets are not in the default
`objectTypes`. `kubernetes-label-selector` beats `kubernetes-id`; `kubernetes-namespace` limits the
lookup to one namespace.

**F4. Pod labels of the first five apps** (offline `helm template`, release name = Application
name; not checked on a live cluster):

| Entity | Chart / release | Pod label |
|---|---|---|
| argocd | `argo-cd` 9.3.7, TF `helm_release.argocd` | `app.kubernetes.io/instance=argocd` |
| atuin | `app-template` 4.6.2, `app-atuin` | `app.kubernetes.io/instance=app-atuin` |
| coder | `coder` 2.37.3, `platform-coder` | `app.kubernetes.io/instance=platform-coder` |
| pocket-id | `app-template` 4.6.2, `platform-pocket-id` | `app.kubernetes.io/instance=platform-pocket-id` |
| backstage | `backstage` 2.10.2, `app-backstage` | `app.kubernetes.io/instance=app-backstage` |

**F5. Multi-cluster behaviour of the plugin** (backend `0.21.12`, frontend `0.12.24` source).
- **Every entity is queried in every configured cluster.** `MultiTenantServiceLocator` returns all
  clusters, and `KubernetesFanOutHandler` runs one fetch per cluster with `Promise.all`.
- **`backstage.io/kubernetes-cluster` exists but only in `singleTenant` mode.**
  `SingleTenantServiceLocator` filters clusters by that annotation; `MultiTenantServiceLocator`
  ignores it. We do not need it: every cluster runs the same five apps, so showing all clusters is
  the point.
- A cluster where the selector matches nothing, and which has no errors, is **dropped from the
  response** (`toObjectsByEntityResponse`). It does not show as an empty card.
- `name` is the card's identity (duplicate names only log a warning, `warnDuplicates`); `title`,
  when set, is shown instead.
- **A down remote cluster does not break the tab.** Network/TLS failures from `node-fetch` are
  `FetchError`s, which are caught per cluster and returned as
  `{ errorType: "FETCH_ERROR", message }` for that cluster only. HTTP 401/403/5xx become typed
  errors through `handleUnsuccessfulResponse`. `KubernetesContent` shows an `ErrorPanel` listing
  the clusters with errors and still renders the healthy clusters. **But** the fan-out is
  `Promise.all` and `node-fetch` has no timeout here, so the whole response waits for the slowest
  cluster. A peer that drops packets (not refuses) can hold the tab until the OS TCP timeout
  (Linux default about 2 minutes). Inferred from source, not measured.
- **`clusterLocatorContinueOnError` is not about down clusters.** It only switches
  `CombinedClustersSupplier` from `Promise.all` to `Promise.allSettled` over cluster **locator
  methods** (config, catalog, GKE…). With one `config` locator it changes nothing. We do not set
  it.

**F6. Tailscale API server proxy** (kb/1437, "Last validated Jun 5, 2026"; source
`tailscale/tailscale` `k8s-operator/api-proxy/proxy.go`, `main`, read 2026-10-25).
- In-process proxy: Helm `apiServerProxyConfig.mode: "true" | "noauth"`, served on the
  **operator's own tailnet hostname** (`operatorConfig.hostname`, chart default
  `tailscale-operator`) on `:443` with a Tailscale-issued (Let's Encrypt) certificate.
- **auth mode** (`"true"`): the proxy **deletes `Authorization`** and all `Impersonate-*` headers
  from the caller, then impersonates the caller's tailnet identity (a tagged node becomes user
  `<node FQDN>` with its tags as groups, or the groups from ACL grants). **An SA bearer token is
  ignored, so the plugin's `serviceAccount` auth does not work in auth mode.**
- **noauth mode**: `rest.AnonymousClientConfig` (the operator adds no credentials) and the request
  headers pass through unchanged. **The plugin's SA bearer token reaches the API server, so this is
  the mode that works with `serviceAccount` auth.** Docs caveat: noauth does not forward client
  certificates (k3s admin kubeconfigs use them); bearer tokens are unaffected.
- The in-process proxy provisions its cert on the **first request**, so the first call can time
  out. A `ProxyGroup` of `type: kube-apiserver` provisions before it is ready, but needs Tailscale
  Services and auto-approvers.
- Prerequisites: HTTPS enabled on the tailnet (already true: the repo's Tailscale Ingresses serve
  HTTPS), and the ACL must allow `tcp:443` to the proxy.

**F7. Reaching `https://<name>.tailc64409.ts.net` from a pod** (kb/1438 egress, DNSConfig docs
"Last validated Oct 8, 2026").
- Egress: an `ExternalName` Service annotated `tailscale.com/tailnet-fqdn: <fqdn>`. The operator
  creates a one-replica proxy StatefulSet in `tailscale-system` (a tailnet device, default tag
  `tag:k8s`) and rewrites `spec.externalName`.
- To keep the real hostname, and so a valid TLS name, the pod must resolve the MagicDNS name to the
  egress proxy. That is what `DNSConfig` does (its nameserver answers for egress `tailnet-fqdn`
  targets), plus a CoreDNS stub `ts.net:53 { forward . <nameserver ClusterIP> }`.

**F8. What the repo has today** (master, read 2026-10-25).
- `terraform/tailscale.tf`: `tailscale_acl` has `count = 0`, so **the ACL is not managed by
  Terraform**. The commented policy is allow-all (`grants: * → *`), with tagOwners
  `tag:k8s-operator` (admins) and `tag:k8s` (admins, `tag:k8s-operator`). **The live policy is
  unknown.**
- `helm_release.tailscale_operator`: no `version` pin, no `apiServerProxyConfig`, no
  `operatorConfig.hostname`. So no API server is on the tailnet today, and every cluster's operator
  registers as `tailscale-operator`. Tailscale de-duplicates names by appending a suffix
  (`-1`, `-2`), so these names are not stable today.
- `terraform/tailscale-dns.tf`: `DNSConfig ts-dns` with a static ClusterIP
  `var.tailscale_nameserver_cluster_ip` (default `10.96.0.20`), gated by
  `tailscale_dnsconfig_enabled` (root default `true`).
  - **prod:** the CoreDNS `ts.net` stub is in `terraform-talos/coredns.tf` (docs/coder-platform.md).
  - Existing variables in `terraform/variables.tf`: `tailscale_dnsconfig_enabled` (bool, default
    `true`, "in-cluster MagicDNS nameserver") and `tailscale_nameserver_cluster_ip` (default
    `10.96.0.20`, "Must match CoreDNS ts.net forward target (terraform-talos Corefile)").
  - **prod (Talos):** `terraform-talos/coredns.tf` disables stock CoreDNS and ships its own via
    `cluster.inlineManifests` (`coredns-ts-net`); the Corefile has
    `ts.net:53 { errors; cache 30; forward . ${var.tailscale_nameserver_cluster_ip} }`, with its
    own copy of the variable ("Must match terraform/ var.tailscale_nameserver_cluster_ip").
  - **k3d:** `examples/complete/main.tf` passes `tailscale_dnsconfig_enabled = var.tailscale_dnsconfig_enabled`
    (example default `false`, "Apply Tailscale DNSConfig after the operator Helm release exists")
    and a literal `tailscale_nameserver_cluster_ip = "10.96.0.20"`. `just k3d-up` runs
    `k3d cluster create` with no CIDR flags, so the Service CIDR is the k3s default
    `10.43.0.0/16`; **`10.96.0.20` is outside it**. No repo file adds a `ts.net` forward to k3s
    CoreDNS. k3s CoreDNS imports `/etc/coredns/custom/*.server` from the optional ConfigMap
    `kube-system/coredns-custom` (k3s `manifests/coredns.yaml`). So FQDN egress does not work on
    k3d today. Inferred from source, not run.
- `locals.tf`: `ts_suffix = env == "prod" ? "" : "-${env}"`. **`just provision` passes
  `-var=env=<ENV or $HOSTNAME>`**, so on k3d `env` is already per host. Two k3d clusters on the
  **same** worker share `$HOSTNAME`, so their Ingress names collide unless `ENV` is set.
- `examples/complete/backend.tf`: local state `terraform.tfstate`; the kubeconfig defaults to
  `<checkout>/kubeconfig`; the k3d name comes from `K3D_CLUSTER_NAME` (default
  `homelab-sandbox`). So **one k3d cluster per checkout**; a second cluster needs a second checkout
  (git worktree) with its own `K3D_CLUSTER_NAME` and `ENV`.

**F9. Certificates and rate limits.**
- `ts.net` is on the Public Suffix List, so each tailnet (`tailc64409.ts.net`) is its own
  registered domain for Let's Encrypt.
- Let's Encrypt (rate-limits page, updated Aug 5, 2026): **5 certificates per exact set of names per
  7 days** (refill 1 per 34 h), **50 per registered domain per 7 days**.
- Every fresh cluster starts with an empty operator state Secret, so the API proxy mints a new cert
  for its hostname on first use. Recreating the same k3d cluster more than about 5 times a week
  breaks that name's HTTPS until the bucket refills. Per-run DR names (`k8s-dr-test-<run_id>`)
  would mint a new name every run and eat into the 50/week domain budget shared with every
  Ingress. Egress proxies do not mint certs (plain TCP forwarding).
- Recreating a cluster also leaves old devices in the tailnet (F11). If an old device still
  holds the name, the new one gets a `-1` suffix.

**F10. Backstage config merging** (`@backstage/config` `reader.cjs.js`). Objects merge across
`--config` files, **arrays do not**: `getOptionalConfigArray` takes the array from the
highest-priority file that has the key. So `kubernetes.clusterLocatorMethods` must live in
**exactly one** config file. The chart passes `extraAppConfig` files **before**
`app-config-from-configmap.yaml` (`appConfig`), so `appConfig` would win. `$file:` substitution
resolves absolute paths and trims trailing whitespace (`config-loader` `include.cjs.js`).

**F11. Ephemeral devices are not supported by the Tailscale operator** (source `tailscale/tailscale`
`main` @ `b71e0f3`, 2026-10-25; chart `cmd/k8s-operator/deploy/chart`).
- **Operator's own device** (also the API server proxy, F6): `cmd/k8s-operator/operator.go`
  `initTSNet` mints its auth key with `Reusable = false`, `Preauthorized = true`, `Tags =
  operatorTags` and **never sets `Ephemeral`**. State persists in a kube Secret (`kubestore`). The
  chart takes only `oauth.clientId`/`clientSecret` (or a WIF audience); there is no auth-key or
  `ephemeral` value.
- **Proxies the operator creates** (Ingress, egress, ProxyGroup): `cmd/k8s-operator/sts.go`
  `newAuthKey` uses the same capabilities, again with no `Ephemeral`. `ProxyClass`
  (`tailscale.com/v1alpha1`) has no ephemeral field (the only "ephemeral" in the CRDs is about
  volumes and the Recorder's local storage).
- History: PR #15508 ("Add ephemeral node support to k8s-operator", operator and proxies) was
  **closed unmerged** on 2025-05-29. The maintainers were worried that ephemeral devices deleted
  after downtime cannot recover. Feature request #21341 (Pod-lifecycle, ephemeral identity) is
  open.
- What does clean up today: when a proxy's Kubernetes resource is deleted while the operator is
  running, the operator deletes that proxy's device from the tailnet (`sts.go` `Cleanup` →
  `Devices().Delete`). Nothing deletes the operator's own device. Nothing runs at all when a k3d
  cluster is deleted outright.
- Repo: `terraform/tailscale.tf` installs the chart with `set_sensitive` `oauth.clientId` /
  `oauth.clientSecret` from `tailscale_oauth_client.k8s_operator` (`scopes = ["devices:core",
  "auth_keys"]`, `tags = ["tag:k8s-operator"]`). So **there is no Terraform or Helm setting that
  makes these devices ephemeral.**
- Ephemeral devices in general are removed 30–60 min after their last activity
  (tailscale.com/docs/features/ephemeral-nodes).

## Value

For one user, this is **a convenience**: `kubectl`, Headlamp (ADR-020) and Argo CD already show
more. It adds pods and logs next to the entity, and now one tab showing the same app in every
cluster. The **main reason to do it now** is that the Argo CD plugin (ADR-022) requires it. So the
change has to stay small.

## Options

### Topology
- **A. Local only.** Each Backstage sees its own cluster. Smallest, but it does not meet
  requirement 2 later unless the config can grow.
- **B. Full mesh over the tailnet.** Each cluster exposes its API server via the Tailscale API
  proxy (noauth) to a dedicated read-only SA token. Each Backstage lists every other cluster with
  that cluster's token. **Chosen as the target**, built in two phases (Decision).
- **C. Hub.** One Backstage sees everything. **Rejected**: every cluster has its own Backstage
  (requirement 2).

### Credentials for remote clusters
- **R1. A separate SA `backstage-remote-reader` plus a `kubernetes.io/service-account-token`
  Secret `backstage-remote-reader-token`**, bound to the same `backstage-read-only` ClusterRole
  **through RoleBindings in the five app namespaces only** (Decision 7). **Chosen.**
  - A pod's projected token cannot be used from another cluster: it is bound to the pod, has a
    short life, and is refreshed only inside that pod.
  - Why not a token Secret for SA `backstage`: that would mint a non-expiring credential for the
    pod's own identity that outlives the pod. A separate SA can be revoked (delete the Secret)
    without touching local Backstage. Audit logs tell remote reads from local ones. It can later
    get a narrower role than local. Cost: one SA, one Secret and one binding, all off by default.
  - `automountServiceAccountToken: false` on it; no pod uses it.
- **R2. Tailscale auth mode with tag-group RBAC, no tokens.** B's proxy impersonates A's egress
  proxy node; B binds the ClusterRole to Group `tag:<egress tag>`. **Rejected for now**:
  - the plugin needs some auth provider, and the bearer token would be a dummy that the proxy strips;
  - it needs a custom egress tag that `tag:k8s-operator` owns, i.e. an ACL change, and the ACL is not
    in Terraform (F8);
  - **any pod** in A that can reach the egress Service gets B read access, not just Backstage.
  - Its upside is real: no token in any state. Revisit if tokens in state become a problem.
- **R3. One token for all clusters.** Not possible: an SA token belongs to one cluster.

### Reaching B's API proxy from a pod in A
- **N1. Egress `ExternalName` Service per remote + DNSConfig + CoreDNS `ts.net` stub; Backstage
  connects to `https://<fqdn>`.** **Chosen.**
  - Verified TLS against the public LE cert: no `caData`, no `skipTLSVerify` (F2).
  - Prod already has DNSConfig and the stub. k3d needs both fixed (F8).
  - One small proxy pod and one tailnet device per remote cluster per consumer cluster: N·(N−1)
    in total (6 for 3 clusters).
- **N2. Egress Service, but connect to its in-cluster name with `skipTLSVerify: true`.** No DNS
  work, but the bearer token goes to an unverified peer, and Backstage logs a startup warning.
  Fallback for a k3d experiment only, if N1's DNS work stalls.
- **N3. `ProxyGroup` `type: egress`** (one HA proxy set for all remotes). Fewer pods at large N,
  but one more CR. Not worth it for 2–3 clusters.
- **N4. Tailscale sidecar in the Backstage pod.** It needs an auth key in the Backstage pod and
  privileged or userspace networking, and the plugin's `node-fetch` cannot use a SOCKS proxy without
  code. Rejected.

### Stale tailnet devices when a k3d cluster is recreated
- **E1. Ephemeral operator and proxy devices** (Vitaly's choice). **Not possible with the stock
  operator** (F11): neither the operator's own device nor its proxies can be made ephemeral by any
  chart value, `ProxyClass` field or Terraform setting. It would need a patched operator, which
  is out of scope. Re-check if #21341 ships.
- **E2. Manual deletion in the Tailscale admin console** (Machines) before recreating a cluster.
  **Chosen** (Vitaly, 2026-10-25; Decision 11): he deletes them himself, by hand.
- **E2b. A `just` recipe that deletes them via the Tailscale API.** Rejected: it needs its own API
  credential (`devices:core`) for a step Vitaly does by hand anyway.
- **E3. A unique hostname per cluster creation** (for example with a run id). Rejected: it breaks
  the stable FQDN other clusters' config points at, and each new name mints a Let's Encrypt cert
  (F9).
- **E4. Pre-generated ephemeral auth key for the operator.** Rejected: the chart and operator
  accept only an OAuth client and mint their own keys (F11).

## Decision

**Target: B + R1 + N1. Build it in two phases. Phase 1 now (local only, with the hook); Phase 2
only when Vitaly starts the multi-k3d test. DR stays untouched.**

### Phase 1: now (local only, hook left open)

1. **Code** (in `backstage/` in this repo). Packages already pinned:
   `@backstage/plugin-kubernetes@0.12.24`, `@backstage/plugin-kubernetes-backend@0.21.12`.
   Backend: `backend.add(import('@backstage/plugin-kubernetes-backend'))`.
   Frontend new system: `createApp({ features })` does **not** auto-discover
   installed packages — import `@backstage/plugin-kubernetes/alpha` and list it
   in `features` next to catalog (ADR-018's scaffold lists features explicitly).
   Image: plugins are compiled in (ADR-018); GitOps `argocd/apps/backstage/values.yaml`
   pins **`tag: sha-7fabee6`** and chart **`backstage.image.digest`**
   `sha256:1bbb67c71b8cc31bb972899112072bfc1a606a316bb58d1213955ac13882b439`.
   Chart 2.10.2 has a `digest` field (takes precedence over tag;
   `common.images.image` renders `repo@sha256:…`). It does **not** take
   `tag: sha-7fabee6@sha256:…` as a values shape. **Primary image publish
   path is `workflow_dispatch`** on `.github/workflows/backstage-image.yml`
   (Vitaly, 2026-10-27: «Не прибирай workflow dispatch і залиш як основний
   варіант для збору docker image для backstage»): job `publish` pushes
   public `ghcr.io/vymarkov/backstage:sha-<7>` (`packages: write`). Push to
   `master` still publishes the same way. **Do not remove dispatch.** PR job
   `build` still does not push. Verified 2026-10-26: dispatch on this PR
   branch ran `publish` (Actions run 40399478997, conclusion success). GHCR
   `docker-content-digest` for `sha-7fabee6` is the digest above. **That tag
   exists only on this PR branch** (commit `7fabee6`). Merge **#56 with a
   merge commit** (not squash/rebase) so that commit stays on `master`.
   Squash or rebase would need a bump to `sha-<merge>` after `publish` on
   master. **Consequence:** any branch with write access can be dispatched
   and push a public `sha-<7>` tag. Restricting that (trusted refs only,
   environment protection) is an **open follow-up** for Vitaly, not decided.
   Optional merge-then-pin to `sha-<merge>` still waits for Vitaly's
   «мерджи». This PR does **not** edit `backstage-image.yml`.
2. **ClusterRole** `backstage-read-only` + ClusterRoleBinding to SA `backstage` in
   `platform-apps`, `count = var.backstage_enabled ? 1 : 0`, in `terraform/backstage.tf`
   (~152–170). **Local ClusterRoleBinding stays for Phase 1** (Vitaly, 2026-10-27:
   «Залишити як є»). Do not replace it with namespaced RoleBindings in this PR.
   - get/list/watch on `pods`, `pods/log`, `services`, `deployments`, `replicasets`,
     `statefulsets`, `daemonsets`, `ingresses`, `horizontalpodautoscalers`, `jobs`, `cronjobs`.
   - get/list on `metrics.k8s.io` `pods` (not `nodes`) so the local Kubernetes tab
     can show CPU/MEMORY. Needs APIService `v1beta1.metrics.k8s.io` Available
     (Vitaly 2026-10-27 on prod: Available; `kubectl top pods -n coder` works).
   - No `configmaps`, `limitranges`, `resourcequotas`; never `secrets`.
   - **`pods/log` stays (decided).** With `permission.enabled: false` every Backstage user can read
     every pod's logs. Today that is one user.
3. **The `kubernetes:` config is rendered by Terraform, not Git** (this is the hook). Per-cluster
   data (own name, remotes, tokens) only exists in each cluster's Terraform root, and arrays do not
   merge (F10), so the block must live in one Terraform-owned file.
   ```hcl
   variable "backstage_remote_clusters" {
     description = "Other clusters this Backstage lists (ADR-021). Key = cluster name shown in the tab."
     type = map(object({
       fqdn  = string           # e.g. tailscale-operator-sbx-b.tailc64409.ts.net
       token = string           # that cluster's backstage-remote-reader token (SOPS tfvars)
       title = optional(string)
     }))
     default   = {}
     sensitive = true
   }

   locals {
     # Keys, FQDNs and titles are not secret; tokens never leave the Secret below.
     backstage_remotes = nonsensitive({ for k, v in var.backstage_remote_clusters : k => { fqdn = v.fqdn, title = v.title } })
     backstage_k8s_clusters = concat(
       [{
         name              = var.env
         title             = "${var.env} (local)"
         url               = "https://kubernetes.default.svc" # required, ignored in-cluster (F2)
         authProvider      = "serviceAccount"                 # no token: in-cluster client
         skipMetricsLookup = false  # local PodMetrics; ClusterRole has metrics.k8s.io pods
       }],
       [for name, c in local.backstage_remotes : {
         name                = name
         title               = coalesce(c.title, name)
         url                 = "https://${c.fqdn}"
         authProvider        = "serviceAccount"
         serviceAccountToken = { "$file" = "/var/run/secrets/backstage-clusters/${name}" }
         skipMetricsLookup   = true  # until remote RoleBindings get metrics.k8s.io pods
       }],
     )
   }

   resource "kubernetes_config_map_v1" "backstage_kubernetes" {
     count = var.backstage_enabled ? 1 : 0
     metadata { name = "backstage-kubernetes", namespace = "platform-apps" }
     data = { "app-config.kubernetes.yaml" = yamlencode({ kubernetes = {
       serviceLocatorMethod  = { type = "multiTenant" }
       clusterLocatorMethods = [{ type = "config", clusters = local.backstage_k8s_clusters }]
       objectTypes = ["pods", "services", "deployments", "replicasets", "statefulsets", "daemonsets",
                      "ingresses", "horizontalpodautoscalers", "jobs", "cronjobs"]
     } }) }
   }

   resource "kubernetes_secret_v1" "backstage_clusters" {
     count = var.backstage_enabled && length(local.backstage_remotes) > 0 ? 1 : 0
     metadata { name = "backstage-clusters", namespace = "platform-apps" }
     data = { for k, v in var.backstage_remote_clusters : k => v.token }
   }
   ```
   (Sketch. The real code uses `kubernetes_namespace_v1.platform_apps` like `backstage.tf` does.
   `nonsensitive` is needed because a sensitive map cannot drive `for_each` / plain ConfigMap data.)
   - **The empty map (default) creates nothing extra:** no Secret, no remote entries. Only the
     ConfigMap with the local cluster. There is no `kubernetes:` block in Git `values.yaml`.
   - `examples/complete` gets the same variable as a passthrough (default `{}`). `examples/disaster-recovery`
     does not.
4. **Helm values** (`argocd/apps/backstage/values.yaml`), identical for every cluster:
   - `serviceAccount.automountServiceAccountToken: true`, with the comment: "Token mounted: the
     Kubernetes plugin uses the in-cluster client (ADR-021). Terraform binds the read-only
     ClusterRole `backstage-read-only`; no Secrets."
   - `backstage.extraAppConfig: [{ filename: app-config.kubernetes.yaml, configMapRef: backstage-kubernetes }]`.
     The ConfigMap is **not** optional. Do not split this PR to make it optional.
   - `backstage.extraVolumes: [{ name: backstage-clusters, secret: { secretName: backstage-clusters, optional: true } }]`
     and `extraVolumeMounts: [{ name: backstage-clusters, mountPath: /var/run/secrets/backstage-clusters, readOnly: true }]`.
     `optional: true` lets the pod start when the map is empty and the Secret does not exist.
   - Reloader annotations on **Deployment metadata** via chart `backstage.annotations` (not
     `podAnnotations`):
     `configmap.reloader.stakater.com/reload: "backstage-kubernetes"` and
     `secret.reloader.stakater.com/reload: "backstage-env,backstage-clusters,backstage-github,backstage-oidc"`.
     `backstage-env` (SopsSecret: DB password + session secret) is in `extraEnvVarsSecrets`
     and must be on this list or a rotate does not restart the pod. Reloader watches
     `platform-apps` (ADR-015). It restarts the Deployment **only after a
     create or change** of a named object (`reloadOnCreate` + later updates). A pod that
     already started with an unchanged object is not rolled. Token / OIDC / GitHub / env
     rotation (`terraform apply` or SopsSecret sync that updates those Secrets) relies
     on Reloader, not `kubectl rollout restart`.
   - **Reloader blast radius in `platform-apps` (accepted chart Role, not hardened):**
     Reloader can `list`/`get`/`watch` every Secret and ConfigMap in the namespace,
     `patch`/`update` Deployments (and DaemonSets/StatefulSets), and `create`/`delete`
     Jobs. A Job it creates can run as **any ServiceAccount in the namespace**, including
     `backstage`. The Backstage pod's `backstage-github` Secret **reuses
     `argocd_github_token`**. Compromising Reloader's SA is therefore enough to restart
     Backstage and to mint a Job that holds the same GitHub token Argo uses. Narrowing
     that Role is **not** in this PR. Reloader hardening is **deferred**
     (Vitaly, 2026-10-27: «Потім»).
   - **No `kubernetes:` key in `appConfig`** (F10). The test checks the image's own
     `app-config*.yaml` has none either.
   - **Prod apply-first (before merge).** `app-backstage` has `autoSync: "true"`: **merge
     deploys to prod via Argo** and needs a **separate go from Vitaly**. Do **not**
     `terraform apply` prod from **`master` before this PR is merged** — those TF
     objects are not on master yet, so that apply cannot create `backstage-kubernetes`.
     **Do not apply `master` after applying this PR and before the merge either.**
     Merging `master` into the prod apply checkout (or applying `master` state)
     between those two steps would **destroy** ConfigMap `backstage-kubernetes`
     and ClusterRole/Binding `backstage-read-only` while Argo is still on the
     old image (`sha-de44643`, no kubernetes plugin). Merge of this PR also
     switches GitOps from **`sha-de44643` to `sha-7fabee6`** and rolls the
     Reloader annotations / `platform-apps` Reloader watch change.
     Order after Vitaly says apply:
     1. Plan from **this PR checkout** against prod (`admin@homelab-talos`). The plan
        must show **only Backstage additions** (ConfigMap `backstage-kubernetes`,
        ClusterRole/Binding `backstage-read-only`, related Backstage TF). It must
        show **no** change to `helm_release.tailscale_operator` (`backstage_remote_reader_enabled`
        stays false on prod; hostname/proxy `set` stays null).
     2. Apply that plan. Then `kubectl get cm -n platform-apps backstage-kubernetes`
        (exists; do not dump Secret YAML). **Stay on this PR checkout until
        merge.** Do not merge `master` into that tree and re-apply in between.
     3. Merge **#56 with a merge commit** (not squash/rebase — image pin below),
        so Argo can mount `extraAppConfig` and roll the new image + Reloader
        Deployment annotations. Merge-first without the ConfigMap crash-loops
        the pod; Reloader cannot create a missing ConfigMap. Same
        apply-before-merge idea as ADR-015 for Homepage. Agents do not apply
        prod.
5. **ADR-019 fit.** `backstage` is the first `platform-apps` app with automount `true`; ADR-019 §3
   allows it ("unless the app calls the Kubernetes API"). ADR-019 gets a one-line note pointing
   here. Names are `backstage-*`; its own SA; Backstage's Role/ClusterRole does not read
   Secrets. Reloader's Role in `platform-apps` is the ADR-019 exception (Reloader SA
   only). Vitaly 2026-10-26 «Даю дозвіл на всі три питання»: the exception **is**
   the chart 2.2.18 Role as rendered (ADR-015 Decision 6), including the extra
   `list`/`get` / Events verbs and the same Role in `homepage` and `reloader`.
   That is so Reloader can restart Backstage when config appears or rotates.
6. **Catalog** (`catalog-info.yaml`): five Components owned by `user:default/vymarkov`, with
   `backstage.io/kubernetes-label-selector` and `backstage.io/kubernetes-namespace`:

   | Component | `kubernetes-label-selector` | `kubernetes-namespace` |
   |---|---|---|
   | `argocd` | `app.kubernetes.io/instance=argocd` | `argocd` |
   | `atuin` | `app.kubernetes.io/instance=app-atuin` | `atuin` |
   | `coder` | `app.kubernetes.io/instance=platform-coder` | `coder` |
   | `pocket-id` | `app.kubernetes.io/instance=platform-pocket-id` | `pocket-id` |
   | `backstage` | `app.kubernetes.io/instance=app-backstage` | `platform-apps` |

   The same annotations work in every cluster, because the release names are the same everywhere.
   No `backstage.io/kubernetes-cluster` (F5).

### Phase 2: when the multi-k3d test starts (all off by default; written and tested together)

7. **Serving side (cluster B), behind `backstage_remote_reader_enabled` (default `false`;
   precondition: `backstage_enabled` and `tailscale_operator_enabled`):**
   - `kubernetes_service_account_v1` `backstage-remote-reader` (`platform-apps`, automount false);
   - `kubernetes_secret_v1` `backstage-remote-reader-token`, `type = "kubernetes.io/service-account-token"`,
     annotation `kubernetes.io/service-account.name`;
   - **`kubernetes_role_binding_v1` `backstage-remote-reader`, `for_each` over the five app
     namespaces `argocd`, `atuin`, `coder`, `pocket-id`, `platform-apps`** (the backstage
     Application's destination is `platform-apps`; all from `argocd/config/features.yaml` /
     `helm_release.argocd`). Each binding references the **existing ClusterRole
     `backstage-read-only`** (a RoleBinding may reference a ClusterRole), so there is one rule set
     and no per-namespace Roles. `pods/log` stays (decided). **No ClusterRoleBinding** for the
     remote reader.
     - Why this works: with `backstage.io/kubernetes-namespace` set, the backend builds namespaced
       paths (`KubernetesFetcher.fetchResource` → `buildResourcePath(…, namespace)`, the namespace
       comes from the entity annotation in `KubernetesFanOutHandler`). Remote metrics stay off
       (`skipMetricsLookup = true`) until those RoleBindings include `metrics.k8s.io` `pods`.
       No `customResources` are set. So no cluster-scope LIST is needed for remotes. Local
       Backstage uses the ClusterRoleBinding and `skipMetricsLookup = false`.
     - What breaks: an entity **without** `kubernetes-namespace`, or one in another namespace, makes
       a cluster-wide LIST. The remote cluster answers 403 and that cluster shows an error card
       (F5). The five catalog entities all set the annotation, so nothing breaks today. Pod
       "events" in the UI are not granted anyway (no `events` in the role, same as local).
     - Ordering: `argocd`, `coder` and `platform-apps` are created by Terraform, but `atuin` and
       `pocket-id` are created by Argo CD (`CreateNamespace`). On a fresh cluster, turn
       `backstage_remote_reader_enabled` on in a **second** `just provision`, after Argo CD
       synced. `just provision` only injects `-var=env=…` (`TF_CLI_ARGS`); extra `-var` on the
       recipe is not forwarded. Enable with
       `TF_VAR_backstage_remote_reader_enabled=true` (never print
       `terraform output -json backstage_remote_reader`). This is the same two-step pattern
       `tailscale_dnsconfig_enabled` already needs for the CRDs. On prod the namespaces exist.
     - **Local SA `backstage` keeps its ClusterRoleBinding** (Decision 2; Vitaly
       2026-10-27 «Залишити як є»). Difference: locally,
       an entity without a namespace annotation still works, and Headlamp-like cluster-wide views
       stay possible. Remotely, only the five namespaces are readable. Local reads use a pod-bound,
       short-lived token that never leaves the cluster; the remote token is long-lived and travels,
       so it gets the narrower grant.
   - `helm_release.tailscale_operator`: when `backstage_remote_reader_enabled` is true, set
     `operatorConfig.hostname = "tailscale-operator${local.ts_suffix}"` and
     `apiServerProxyConfig.mode = "noauth"`. When the flag is false, omit both (`set = null`)
     so the chart defaults stay (`tailscale-operator`, proxy off). Prod stays
     `tailscale-operator` (empty `ts_suffix`); a k3d cluster becomes
     `tailscale-operator-<env>` **only after** Phase 2 is on. That is a stable MagicDNS
     name, and so a stable cert name (F9). Turning the flag on renames a live operator
     that still uses the chart default and mints a new cert. The name only stays free if
     the previous cluster's devices are gone: ephemeral devices are not available
     (F11, E1), so Vitaly deletes them by hand before a recreate (Decision 11);
   - `output "backstage_remote_reader"` (sensitive) = `{ fqdn = "tailscale-operator${local.ts_suffix}.${var.tailnet_network_name}.ts.net", token = <secret data token> }`.
   - **No new cluster-name variable.** `env` already is the cluster name (`ts_suffix`, F8);
     each k3d cluster gets its own `ENV`.
8. **Consumer side (cluster A), driven by the same `backstage_remote_clusters` map:**
   - `kubernetes_service_v1` `backstage-k8s-<name>` per entry (`for_each` over the non-sensitive
     keys) in `platform-apps`: `type = ExternalName`, `external_name = "placeholder"`,
     annotation `tailscale.com/tailnet-fqdn = <fqdn>`, with
     `lifecycle { ignore_changes = [spec[0].external_name] }` because the operator rewrites it.
     Precondition: `tailscale_operator_enabled && tailscale_dnsconfig_enabled`.
   - **k3d DNS fix, reusing the existing variables (no new flag):**
     - `examples/complete/main.tf`: change the literal `tailscale_nameserver_cluster_ip = "10.96.0.20"`
       to `"10.43.0.20"` (inside the k3s Service CIDR). The example root is k3d-only, so prod is
       untouched (prod uses the root default `10.96.0.20`, matched by the Talos Corefile).
     - Add **one** resource for the k3s `ts.net` forward, `kubernetes_config_map_v1`
       `kube-system/coredns-custom` with
       `ts.server = "ts.net:53 {\n  errors\n  cache 30\n  forward . 10.43.0.20\n}"` (the same block
       as the Talos Corefile), `count = var.tailscale_dnsconfig_enabled ? 1 : 0`. It lives in
       **`examples/complete/`** (the k3d root), like `terraform-talos/` owns the Talos Corefile.
       Both the module argument and the ConfigMap use one `local` IP, so they cannot drift.
       Putting it in `terraform/` would also create a useless `coredns-custom` on Talos, where
       CoreDNS doesn't read it. Telling k3s from Talos there would need a new flag, so it doesn't
       go there.
     - k3d then needs `-var=tailscale_dnsconfig_enabled=true` on the second `just provision`
       (CRDs must exist first, as the example's variable description already says). Prod needs
       nothing.
     - Check during the test: k3s reloads `coredns-custom` (the `reload` plugin) without a restart.
       If not, `kubectl -n kube-system rollout restart deploy/coredns`.
9. **ACL gate / Phase 2 runbook (before turning `backstage_remote_reader_enabled` on
   anywhere that is not the already-approved k3d sandbox).** Terraform does not
   manage the ACL (`tailscale_acl` `count = 0`, F8). **Gate:** in **Tailscale admin
   → Access controls**, confirm `tag:k8s` (egress) may reach `tag:k8s-operator`
   (API proxy) on `tcp:443`. Allow-all: nothing to change. If tightened, the grant
   is `{ "src": ["tag:k8s"], "dst": ["tag:k8s-operator"], "ip": ["tcp:443"] }`.
   **No per-cluster tags for any-to-any.** Then: namespaces `atuin` and `pocket-id`
   exist; `TF_VAR_backstage_remote_reader_enabled=true` on a **second** provision
   (hostname + `apiServerProxyConfig.mode=noauth` mints a cert — prod must keep
   this flag **false** until Vitaly starts Phase 2); never print
   `terraform output -json backstage_remote_reader`. k3d sandbox on
   `homelab-sandbox-101` already ran this with Vitaly's 2026-10-26 permit.
10. **Token delivery.** B's token goes into A's SOPS tfvars (`backstage_remote_clusters`). For the
    k3d test, both states are on the same worker. A git-ignored, `0600`
    `examples/complete/backstage-remote.auto.tfvars.json` can be written from B's
    `terraform output -json backstage_remote_reader` through `jq`, never printed to the terminal.
    Then re-run `just provision` in A and restart Backstage: config, `$file` and `subPath` mounts
    are read at start.
11. **Stale tailnet devices: manual deletion (E2), decided by Vitaly on 2026-10-25.** Before he
    recreates a k3d cluster, Vitaly deletes that cluster's old devices himself in the **Tailscale
    admin console → Machines** (filter by `-<env>` or tags `tag:k8s-operator` / `tag:k8s`): the
    operator (= API proxy) `tailscale-operator-<env>` and its proxy devices. No `just` recipe, no
    Tailscale API credential, nothing in Terraform. Agents never delete devices and never recreate
    clusters. If tailscale#21341 ships ephemeral operator devices, revisit E1.

**Non-goals.**
- DR: `examples/disaster-recovery` does not set `backstage_enabled`, `backstage_remote_reader_enabled` or remote
  entries. Each run has a new URL, CA and token, and a new cert name (F9). Every other cluster's
  Terraform would have to re-run per DR run.
- Not added: catalog/GKE locators, `clusterLocatorContinueOnError` (F5), the
  `backstage.io/kubernetes-cluster` annotation (F5), `customResources`, `podDelete`, a permission
  policy, `ProxyGroup`s, Headlamp links, any Argo CD bits (ADR-022).

**What to delete.**
- The `values.yaml` comment "Backstage does not call the Kubernetes API" (step 4).
- ADR-018's removal of the Kubernetes plugin (Decision 2, step 3): mark it superseded by ADR-021.
- Deliberately not added: a separate `backstage-k8s-reader` SA/token for local, a
  `BACKSTAGE_K8S_LOCAL_TOKEN` env, a `ca.crt` volume, `BACKSTAGE_CLUSTER_TITLE`, a hub cluster,
  `caData` for remotes (LE is publicly trusted), a separate `cluster_name` variable.

## Consequences

**Positive**
- Phase 1 stays small: two RBAC resources, one ConfigMap, one empty-by-default variable, values
  wiring and catalog entries. Adding a cluster later is data, not a redesign.
- Local access keeps the pod's projected, short-lived token; no token in state for local.
- The remote design uses only stock pieces: operator API proxy, egress Service, DNSConfig.
  Verified TLS, no `skipTLSVerify`.
- A dead remote shows as an error card for that cluster; the other clusters still render (F5).
- `just destroy` removes everything. No `prevent_destroy`, no state-rm. Every new resource is
  `count`/`for_each` and is off or empty by default. **We never run `just destroy` /
  `just k3d-down`**; only Vitaly does (Let's Encrypt limits, F9). Recreating a k3d
  cluster is something he does himself.

**Negative / risks: blast radius once Phase 2 is on (be honest)**
- **A compromised Backstage in any cluster holds read tokens for all the others.** Each token
  grants get/list/watch in the **five app namespaces** of that cluster on pods (including **env
  values written in pod specs**), `pods/log` (logs can contain secrets), services, workloads and
  ingresses. No Secrets, no `kube-system`, `tailscale-system`, `postgresql` or other namespaces.
- The tokens are **long-lived bearer tokens** (no expiry until the Secret is deleted). They work
  from **any tailnet device** that can reach B's API proxy, not just from A's Backstage.
- Each token is stored in: B's Terraform state (the token Secret), A's Terraform state (Secret
  `backstage-clusters`), A's SOPS tfvars, and Secret `backstage-clusters` in A. Anyone who can
  read Secrets in A's `platform-apps` gets them: cluster admins, and Argo CD's controller if it has
  Secret read. So does anyone with A's state or the SOPS age key.
- One token per serving cluster is shared by all consumers. Cutting off one consumer means
  rotating it for all.
- noauth puts every serving cluster's API server endpoint on the tailnet. It still needs valid
  credentials, but anonymous discovery endpoints (`/version` etc.) become tailnet-visible.
- Namespaced remote grant (chosen): a new entity in another namespace needs that namespace added
  to the RoleBinding list on every serving cluster, or it shows a 403 card. On a fresh cluster the
  remote reader flag goes on in a second provision (`atuin`/`pocket-id` are created by Argo CD).
- NetworkPolicy stays behind `network_policies_enabled`. Platform-apps policies are ingress-only,
  so Backstage → egress proxy is not blocked.
- **Stale tailnet devices:** ephemeral devices are not possible with the stock operator (F11).
  When a k3d cluster is recreated without cleanup, its operator (= API proxy) and proxy devices
  stay. The new operator then registers as `tailscale-operator-<env>-1`, and the other clusters'
  `fqdn` (and verified TLS) no longer match. Vitaly deletes the old devices by hand first
  (Decision 11); if he forgets, the remote card for that cluster fails until he does.
  The operator recovers when a device is deleted in the console (tailscale#9773, fixed in
  1.53.100).
- Slow tab when a remote drops packets (F5); first call to a fresh API proxy can time out (F6).
- Let's Encrypt: frequent k3d recreation can exhaust 5 certs/week for that operator name (F9).
- `backstage` is an exception to ADR-019's automount default. Reloader is a second,
  documented exception (Vitaly 2026-10-25 «Так, робимо виключення для reloader»;
  2026-10-26 «Даю дозвіл на всі три питання»): chart 2.2.18 Role as rendered,
  same Role in `homepage` / `platform-apps` / `reloader` (ADR-015 Decision 6).
  Reloader blast radius in `platform-apps` is accepted for now; **hardening
  deferred** (Vitaly, 2026-10-27: «Потім»).
  If ADR-022 is dropped, this ADR is a revert candidate.
- Local Backstage SA keeps its **ClusterRoleBinding** (`terraform/backstage.tf`
  ~152–170) for Phase 1 (Vitaly, 2026-10-27: «Залишити як є»).
- **Local PodMetrics:** the local cluster entry has `skipMetricsLookup = false`
  and ClusterRole `backstage-read-only` can `get`/`list` `metrics.k8s.io` `pods`
  (not `nodes`). Remote cluster entries stay `skipMetricsLookup = true` until
  their namespaced RoleBindings get the same apiGroup. CPU/MEMORY in the tab
  still need APIService `v1beta1.metrics.k8s.io` Available on that cluster.

## Follow-up

- **[ADR-022](ADR-022-backstage-argocd-plugin.md): Argo CD community plugin (Proposed).**
  Its README "Prerequisites": "Please install and configure the frontend and backend
  Kubernetes plugins…". This ADR is its prerequisite. Remote Argo instances wait on
  this ADR's remote step.
- **Reloader Role hardening** in `platform-apps` (chart 2.2.18
  `reloader-namespaced-rules` cannot drop the extra verbs). Deferred
  (Vitaly, 2026-10-27: «Потім»). Not in this PR.
- **Replace the local Backstage ClusterRoleBinding** (`backstage-read-only`
  on SA `backstage` in `terraform/backstage.tf` ~152–170) **with namespaced
  RoleBindings** (same shape as Phase 2 remote-reader). Deferred for Phase 1
  (Vitaly, 2026-10-27: «Залишити як є»).
- **Restricting Backstage image `workflow_dispatch`** (trusted refs only,
  GitHub environment protection, or similar): **open for Vitaly**, not
  decided. Dispatch stays the primary publish path (quote in Decision 1).

## Open questions

- **Merge method:** #56 must use a **merge commit** (not squash/rebase), or
  bump GitOps to `sha-<merge>` after `publish` on master. `sha-7fabee6`
  exists only on this PR branch. Optional merge-then-pin still waits for
  Vitaly's «мерджи»; do not merge this PR from the agent.
- **Image `workflow_dispatch` restrictions** (trusted refs only, environment
  protection): open for Vitaly; not decided. Primary publish path stays
  dispatch (Vitaly, 2026-10-27).
- Local ClusterRoleBinding: keep Phase 1 (Vitaly, 2026-10-27 «Залишити як є»).
- Reloader Role hardening: deferred (Vitaly, 2026-10-27 «Потім»).
- `backstage-env` on the Reloader secret list: keep (Vitaly, 2026-10-27 «Так»).
- Stale devices were decided on 2026-10-25 (Decision 11).
  (`workflow_dispatch` / local k3d import were done 2026-10-26; GitOps pin
  is `sha-7fabee6`.)

## Test plan outline

k3d only, via `just provision`; we never run `just destroy` / `just k3d-down` (only Vitaly does,
when he chooses to recreate a cluster). No secret values printed; no `kubectl get secret -o yaml`.

**Phase 1 (one cluster)**
1. **Build:** `yarn install && yarn tsc && yarn build:backend` in `backstage/`;
   `yarn why @backstage/plugin-kubernetes-react` → one copy. Grep the image's `app-config*.yaml` for
   `kubernetes:` → none.
2. **Static:** `terraform fmt -check` / `validate` in `terraform/` and `examples/complete/`. With
   `backstage_enabled=false`, no new resources. With the default empty map, the plan has the
   ConfigMap and no `backstage-clusters` Secret. `examples/disaster-recovery/` is unchanged.
3. **Provision:** `just provision` with `backstage_enabled=true`, `network_policies_enabled=true`.
4. **RBAC:** `kubectl auth can-i --as=system:serviceaccount:platform-apps:backstage`:
   `list pods -A` yes; `get pods --subresource=log -A` yes; `list pods.metrics.k8s.io`
   yes; `get secrets -A` no; `delete pods -A` no; `list configmaps -A` no.
5. **Pod:** automount `true`, SA `backstage`; it starts without Secret `backstage-clusters`
   (optional volume).
6. **Plugin:** the `backstage` and `argocd` tabs show one card `<env> (local)` with pods and logs; no
   401/403/TLS errors in the log.

**Phase 2 (two k3d clusters on one machine: the sandbox worker `homelab-sandbox-101`)**
7. **Resources first:** on `homelab-sandbox-101`, check free CPU, RAM and disk (`nproc`,
   `free -h`, `df -h`, `docker stats --no-stream`) against two full stacks (Argo CD, Coder,
   Pocket ID, Postgres, Backstage, Tailscale proxies). Stop if it is short; don't start cluster B.
8. **Second checkout:** `git worktree add ../k8s-homelab-b`. Cluster A uses
   `K3D_CLUSTER_NAME=homelab-a ENV=sbx-a`, cluster B uses `K3D_CLUSTER_NAME=homelab-b ENV=sbx-b`.
   Each checkout has its own local state and `kubeconfig`. In each: `just k3d-up` (creates the
   cluster, so only on Vitaly's go-ahead; he owns cluster lifecycle), then `just provision`.
   Then, after Argo CD synced, a second `just provision` with
   `TF_VAR_tailscale_dnsconfig_enabled=true` and
   `TF_VAR_backstage_remote_reader_enabled=true` (the recipe overwrites
   `TF_CLI_ARGS` to `-var=env=…` only; extra `-var` flags on the just command
   are not forwarded). Always
   export the matching `K3D_CLUSTER_NAME`: `just` recipes default to `homelab-sandbox`.
   - Before the first `k3d-up` of a name used before: in the Tailscale admin → Machines, check
     that no old `tailscale-operator-sbx-a` / `-sbx-b` (or their proxies) remain. If they do,
     Vitaly deletes them by hand (Decision 11); we only check and report.
9. **Remote reader RBAC** on each cluster,
   `--as=system:serviceaccount:platform-apps:backstage-remote-reader`:
   `list pods -n atuin` / `-n coder` / `-n pocket-id` / `-n argocd` / `-n platform-apps` yes;
   `get pods --subresource=log -n atuin` yes; `list pods -A` **no**; `list pods -n kube-system`
   no; `get secrets -n platform-apps` no; `delete pods -n atuin` no.
   - k3d DNS: `kubectl -n kube-system get cm coredns-custom` exists, and the nameserver Service
     has ClusterIP `10.43.0.20`.
10. **Tailnet:** devices `tailscale-operator-sbx-a` and `-sbx-b` exist, with no `-1` suffix. The
   egress Services `backstage-k8s-sbx-b` (in A) and `backstage-k8s-sbx-a` (in B) have ready proxy
   pods. From a `platform-apps` test pod in A, `nslookup tailscale-operator-sbx-b.tailc64409.ts.net`
   → the egress pod IP; `curl -sS -o /dev/null -w '%{http_code}' https://…/version` → a status code
   with verified TLS (no `-k`).
11. **Cross-cluster tab:** write each side's `backstage-remote.auto.tfvars.json` (step 10 of the
    Decision; no printing), `just provision`, restart Backstage. In A, the `argocd` tab shows two
    cards, `sbx-a (local)` and `sbx-b`, with pods and logs; the same the other way round in B.
12. **Down-cluster behaviour:** scale B's operator Deployment to 0 (reversible; not `just destroy`).
    A's tab shows an error card for `sbx-b` and still renders `sbx-a`. Note how long it takes. Scale
    back.
13. **Teardown sanity (read-only):** `terraform plan -destroy` in both checkouts lists the new
    resources cleanly. Do not apply it.

## Sources

- backstage.io/docs/features/kubernetes/installation, …/configuration (fetched 2026-10-25)
- npm `@backstage/plugin-kubernetes@0.12.24` (`exports`, `dist/alpha/*`, `dist/KubernetesContent.esm.js`);
  `@backstage/plugin-kubernetes-backend@0.21.12` (`dist/auth/ServiceAccountStrategy.cjs.js`,
  `dist/service/{KubernetesConnection,KubernetesFanOutHandler,KubernetesFetcher}.cjs.js`,
  `dist/cluster-locator/{index,ConfigClusterLocator}.cjs.js`,
  `dist/service-locator/{MultiTenant,SingleTenant}ServiceLocator.cjs.js`); `@backstage/config`
  (`dist/reader.cjs.js`); `@backstage/config-loader` (`dist/sources/transform/include.cjs.js`)
- backstage/charts `charts/backstage` `values.yaml` and `templates/backstage-deployment.yaml`
  (`extraAppConfig`, main)
- tailscale.com/kb/1437 (API server proxy, validated Jun 5, 2026), kb/1438 (egress), DNSConfig docs
  (validated Oct 8, 2026); `tailscale/tailscale` main: `k8s-operator/api-proxy/proxy.go`,
  `cmd/k8s-operator/deploy/chart/values.yaml` (read 2026-10-25)
- Tailscale operator ephemeral: `cmd/k8s-operator/operator.go` (`initTSNet`), `cmd/k8s-operator/sts.go`
  (`newAuthKey`, `Cleanup`), chart `values.yaml` (main @ b71e0f3, 2026-10-25); github.com/tailscale/tailscale
  PR #15508 (closed unmerged), issues #21341, #9773; tailscale.com/docs/features/ephemeral-nodes
- letsencrypt.org/docs/rate-limits (updated Aug 5, 2026); publicsuffix.org list (`ts.net`)
- k3s `manifests/coredns.yaml` (`coredns-custom`, `*.server`); docs.k3s.io (`10.43.0.0/16`)
- Repo (master): `terraform/{tailscale,tailscale-dns,locals,backstage,variables}.tf`,
  `terraform-talos/coredns.tf`, `argocd/config/features.yaml`, `argocd/bootstrap/applicationset.yaml`,
  `examples/complete/{main,variables,backend}.tf`, `examples/complete/justfile`, `justfile`,
  `docs/coder-platform.md`, `argocd/apps/backstage/values.yaml`, `catalog-info.yaml`, ADR-018,
  ADR-019; offline `helm template` of `argo-cd` 9.3.7, `app-template` 4.6.2, `coder` 2.37.3,
  `backstage` 2.10.2
