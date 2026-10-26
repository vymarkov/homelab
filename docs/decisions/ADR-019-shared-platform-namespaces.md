# ADR-019: Shared `platform-apps` and `platform-system` namespaces

- Status: Proposed
- Date: 2026-10-24
- Deciders: Vitaly Markov
- Related: ADR-018 (Backstage, PR #47), PR #42 (namespace bootstrap race)
- Spec: `docs/superpowers/specs/2026-10-24-shared-platform-namespaces-design.md`

## Context

Every app has its own namespace (`homepage`, `linkding`, `atuin`, `pocket-id`,
`coder`, ...). Each new app adds a namespace, an ApplicationSet entry and, for
Terraform-owned namespaces, a count-gated `kubernetes_namespace_v1`.

Terraform writes the OIDC Secret, the `*-public` ConfigMap and the Tailscale
Ingress into the app namespace before Argo's first sync. So the namespace must
exist at apply time. When Argo owned it, we hit the bootstrap race fixed in PR #42.

The prod cluster (`admin@homelab-talos`) runs only flannel, which does not
enforce NetworkPolicy (confirmed by Vitaly). Versions observed 2026-10-24 via
`kubectl get nodes -o wide` / `kubectl get ds -n kube-system -o wide`
(read-only): Talos v1.14.0, k8s v1.36.0, `ghcr.io/siderolabs/flannel:0.28.9`.
k3s/k3d enforces NetworkPolicy with embedded kube-router, so a k3d test says
nothing about prod.

## Decision

1. **Placement rule, new apps only.**
   - `platform-system`: things other apps depend on (IdP such as Pocket ID,
     controllers without finalizer-bearing CRs, databases).
   - **Operators whose CRs carry finalizers never go into either shared
     namespace.** Each gets its own `<operator>-system` namespace (for
     example `cnpg-system`, `tailscale-system`). Two reasons:
     - Terraform: a release installed into `platform-system` references
       `kubernetes_namespace_v1.platform_system`, while that namespace
       `depends_on` the release (§2), which is a dependency cycle. Using the
       string local instead avoids the cycle but drops the ordering.
     - Destroy: an operator deleted together with its finalizer CRs (same
       namespace) cannot clear those finalizers, so the namespace stays
       `Terminating`.
     Its CRs may live in a shared namespace; the operator itself does not.
   - `platform-apps`: apps people open in a browser (Backstage, Homepage-like,
     Linkding-like).
   - The Argo name prefix (`app-*` / `platform-*`) is not the criterion.
     Coder has the `platform-` prefix but is a human-facing app.
   - Existing apps stay where they are.
2. **Terraform owns both namespaces** in `terraform/namespaces.tf`. They are
   always created, with no `count` and no flag. So a per-app flag (for example
   `backstage_enabled = false`) never deletes them. Only a full destroy
   deletes them, which is intended. Argo entries in these namespaces set
   `createNamespace: "false"`. The names are locals
   (`platform_apps_namespace`, `platform_system_namespace`), per AGENTS.md.
   **Destroy order:** a CR with a finalizer must be deleted while its
   operator still runs, or the namespace stays `Terminating` and the destroy
   times out. Both namespaces `depends_on` the Terraform releases of the
   operators that live in *other* namespaces (`helm_release.argocd` in
   `argocd`, `sops_secrets_operator` in `sops`, `tailscale_operator` in
   `tailscale-system`), so Terraform deletes the shared namespaces (and the
   CRs in them) first. Argo-managed operators (for example
   `platform-cnpg-operator` in `cnpg-system`) have no Terraform release; they
   are covered by `helm_release.argocd`, because the shared namespaces go
   while Argo CD and everything it runs are still up. A new Terraform-managed
   operator (in its own namespace, §1) whose CRs live here is added to the
   list. No `prevent_destroy`, no `terraform state rm`.
3. **Separation inside a shared namespace (review-time, not runtime).**
   - Each app sets `serviceAccount.name: <app>` explicitly, so nothing runs as
     `default`, with `automountServiceAccountToken: false` unless the app
     calls the Kubernetes API. Backstage is that exception (ADR-021).
   - No app gets a Role that can `get`/`list`/`watch` Secrets.
     **Exception (Vitaly, 2026-10-25, confirmed 2026-10-26): Stakater Reloader
     only, in `platform-apps`.** Reloader lives in `reloader`
     (`watchGlobally: false`). Its Role in `platform-apps` is bound to
     Reloader's SA (not Backstage's). **Agreed set:** `get`/`list`/`watch` on
     Secrets and ConfigMaps; `update`/`patch` on Deployments, DaemonSets,
     StatefulSets; `create`/`delete` on Jobs; no ClusterRole. **Rendered Role
     (chart 2.2.18, cannot be reduced via Helm values):** that agreed set
     plus `list`/`get` on those workloads, `list`/`get` on CronJobs,
     `list`/`get` on Jobs, and `create`/`patch` on Events. Those extras are
     chart-hardcoded in `reloader-namespaced-rules`; they are **open
     questions for Vitaly**, not a silent expansion of the exception.
     Do not copy this onto another app SA. Homepage has a separate Reloader
     Role (ADR-015); that namespace is not this shared-namespace rule.
   - Every app resource (Secret, ConfigMap, ServiceAccount, Service, Ingress) is
     named `<app>` or `<app>-*`, and every Secret/ConfigMap an app references
     (`secretKeyRef`, `configMapKeyRef`, `envFrom`, `volumes[].secret`,
     `imagePullSecrets`, chart `extraEnvVarsSecrets` / `extraAppConfig`) is
     `<app>` or `<app>-*`.
   - Review enforces these rules with the checklist in AGENTS.md; no script
     or CI step checks them (see Alternatives, offline guard script).
4. **NetworkPolicy is written but off.** Default-deny ingress per shared
   namespace plus a per-app allow, behind `network_policies_enabled = false`.
   It is turned on by a separate CNI ADR. Once on, default-deny on
   `platform-system` blocks every consumer in other namespaces, and Homepage
   `siteMonitor` probes to in-cluster URLs. That ADR must list those allows.
5. **First consumer: Backstage (PR #47)** goes straight into `platform-apps`.
   `kubernetes_namespace_v1.backstage` and the `backstage_namespace` local are
   removed, and ADR-018 is updated. This ADR's namespaces land on `master`
   first; #47 merges `master` and then moves Backstage.

## Alternatives Considered

### Namespace per app (status quo)

Hard isolation for free, but each app repeats the namespace boilerplate and the
count-gated namespace. **Rejected** for new apps. Existing apps keep it.

### Argo owns the namespaces (`CreateNamespace=true`)

The namespace would not exist when Terraform writes the OIDC Secret, the
ConfigMap and the Ingress. This brings back the PR #42 race. **Rejected.**

### Turn NetworkPolicy on now

Flannel on prod ignores it. It would look like isolation without being
isolation, and only k3d would test it. **Rejected** until the CNI ADR.

### No operators or controllers in shared namespaces at all (option b)

Safe, but stricter than needed: a controller without finalizer CRs has no
destroy problem and would get its own namespace for nothing. **Rejected.**

### Operators in `platform-system`, without `depends_on` (option c)

No cycle, but nothing orders the destroy, and the operator dies with its CRs, so
the namespace hangs in `Terminating`. **Rejected.**

### `lifecycle { prevent_destroy = true }` on the namespaces

It fails every destroy plan of the root module. That breaks `just destroy`
and the `dr-test.yaml` destroy step. No count is enough to stop a per-app flag
from deleting a shared namespace. **Rejected.**

### Offline guard script (`just` recipe plus CI step)

Considered and dropped on 2026-10-24: a bash guard with a self-test is too much
code for the current number of apps here (one, Backstage). The review
checklist in AGENTS.md replaces it. **Rejected** for now.

## Consequences

### Positive

- A new app adds no namespace code. It sets `namespace: platform-apps` and
  `createNamespace: "false"`.
- Turning an app off cannot delete another app's namespace.

### Risks

- **No runtime Secret isolation on prod.** RBAC does not control Secret
  *mounts*: any Pod in a shared namespace can `secretKeyRef`, `envFrom` or
  mount any Secret there, whatever its ServiceAccount, and Argo's controller
  creates those Pods. Nothing on prod blocks pod-to-pod traffic either
  (flannel). The only wall is review, which checks names and references in
  Git, not what runs. Per-app ServiceAccounts and no Secret-reading Roles
  only stop API reads. Do not put an app here whose
  Secrets must stay hidden from the other apps; give it its own namespace.
- **Review is the only check (known risk).** Nothing enforces the §1 and §3
  rules automatically. A missed foreign `secretKeyRef`, a name clash, or an
  operator chart under another name (for example `cloudnative-pg`) reaches
  the cluster. Accepted while few apps live here.
- A full destroy (`just destroy`, the DR destroy step) deletes both namespaces
  and everything in them. That is intended; `just destroy` works as before.
  If a finalizer-bearing CR's operator is neither in the namespaces'
  `depends_on` nor Argo-managed, or runs in a shared namespace against §1, the
  namespace hangs in `Terminating`, the destroy times out, and DR's
  `continue-on-error` hides it. Spec §6 check 6 runs after Backstage is synced
  to catch this.
- AGENTS.md says no `kubernetes_namespace` for Helm-managed namespaces unless
  shared by several releases. Terraform already owns eight on `master`:
  `postgresql`, `sops`, `argocd` (`kubernetes_namespace_v1.argocd_backup`,
  `local.argocd_backup_namespace = "argocd"`), `cursor-agents` (the module's
  `var.cursor_self_hosted_agents_config.namespace`, default
  `"cursor-agents"`), `pocket-id`, `homepage`, `coder`, `coder-workspaces`.
  The Don'ts bullet gets a pointer to these and to this ADR.

## Implementation notes

| Phase | What | Where |
|-------|------|-------|
| 1 | `namespaces.tf` (with `depends_on`), `network-policies.tf` (off), AGENTS.md (rules and review checklist). Done when k3d checks 1, 2, 7, 8, 6 pass | PR on `master` |
| 2 | Backstage moves to `platform-apps` (namespace resource dropped, own ServiceAccount, allow policy), `examples/complete` passes `backstage_enabled` through (check 2), ADR-018 text updated | PR #47, after merging `master` |
| 3 | k3d verification (spec §6), check 6 after check 3 | `homelab-sandbox` on `homelab-cursor-agent-prod-0/1/2` |

**Check 8** (spec: `platform-system` after apply has only
`serviceaccount/default` and `configmap/kube-root-ca.crt`): still the prod
expectation. k3d Mailpit (ADR-023) is a test-only, operator-less SMTP
catcher (`examples/complete`, default on; set `mailpit_enabled=false` to skip).
When it is on, `platform-system` also has Mailpit’s SA, Deployment and
Service. That does not put an operator or finalizer CRs in the shared
namespace. Check 8 on k3d with Mailpit on should allow those three objects.

Out of scope:
- moving existing apps;
- moving CNPG out of `postgresql` (a data migration with backup, done separately);
- replacing the CNI and turning NetworkPolicy on;
- ResourceQuota and LimitRange.
