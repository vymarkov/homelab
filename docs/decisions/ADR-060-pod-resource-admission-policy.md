# ADR-060: Require CPU and memory requests and limits for Pods with ValidatingAdmissionPolicy

- Status: Accepted (owner, 2027-01-01)
- Service binding amendment: Approved for implementation (owner, 2027-01-01)
- Date: 2027-01-01
- Deciders: owner
- Related:
  - [ADR-003](ADR-003-two-command-platform-bootstrap.md) (platform components in Terraform, day-2 apps through Argo CD)
  - [ADR-015](ADR-015-stakater-reloader.md) (Reloader; out of scope here, see Decision)
  - [ADR-019](ADR-019-shared-platform-namespaces.md) (`platform-apps` and `platform-system` namespace rules)
  - [ADR-033](ADR-033-prefer-git-over-runtime-scripts.md) (committed Git state over runtime `kubectl`/`patch` changes)
  - [ADR-036](ADR-036-cloudflare-operator-atuin-public.md) (cloudflare-operator; its generated Deployment is a phase 2 blocker)
  - [ADR-037](ADR-037-pocket-id-operator.md) (pocket-id-operator; values gap in phase 2)
  - [Rollout plan](../rollouts/ADR-060-pod-resource-admission-policy.md)

## Context

The owner chose runtime enforcement for CPU and memory requests and limits.
The Kubernetes API server checks matching Pods whether they come from Argo
CD, an operator, a workload controller or a direct API request.

The container-scope amendment covers application containers and sidecars.
The service binding amendment keeps one shared Kubernetes
`ValidatingAdmissionPolicy` (VAP) and makes every in-scope service in the
inventory eligible for independent opt-in through its own
`ValidatingAdmissionPolicyBinding`. A service is an application, operator or
controller-generated workload in this ADR. Selectors match Pod API
requests. Production rollout requires a separate owner go after sandbox
verification.

### Findings (checked 2027-01-01)

#### API, CEL and upgrade facts

- **F1. Stable native API, open-source edition.** `ValidatingAdmissionPolicy`
  and `ValidatingAdmissionPolicyBinding` are cluster-scoped
  `admissionregistration.k8s.io/v1`, stable since Kubernetes 1.30
  ([Kubernetes docs](https://kubernetes.io/docs/reference/access-authn-authz/validating-admission-policy/)).
  The prod cluster is Kubernetes `v1.36.0` on Talos; the reused k3d sandbox
  has run k3s `v1.32.5` (ADR-041, ADR-052). Both support the stable API.
  There is no paid tier, vendor license or feature-gate dependency for the
  admission API itself. Source checked at
  `kubernetes/kubernetes` `v1.36.0`: API types in
  `staging/src/k8s.io/api/admissionregistration/v1/types.go`, validation in
  `staging/src/k8s.io/apiserver/pkg/admission/plugin/policy/validating/validation.go`.
- **F2. Required match fields.** `spec.matchConstraints.resourceRules` must
  be non-empty, and every rule must have at least one operation
  (`admission-validation.go:539`). `operations: ["CREATE", "UPDATE"]` is
  valid. `validationActions` accepts `Deny`, `Warn` and `Audit`; `Deny`
  cannot be combined with `Warn` for the same binding, and `Deny` is the
  enforcement action required here.
- **F3. Resource rules and subresources.** A rule with `resources: ["pods"]`
  matches the main Pod resource only, not subresources. `pods/*` would match
  every subresource. Kubernetes 1.36 has `pods/resize` for in-place resource
  updates (`pkg/registry/core/pod/storage/storage.go`,
  `pkg/registry/core/pod/strategy.go`) and `pods/ephemeralcontainers` for
  `kubectl debug`-style containers.
  `InPlacePodVerticalScaling` is GA in 1.35 and locked on in 1.36
  (`kube_features.go:1534`); `InPlacePodVerticalScalingInitContainers` is
  beta and enabled by default in 1.36. A policy that matches only `pods` with
  `CREATE` is bypassed by an in-place resize; a policy that matches
  `pods` `CREATE`+`UPDATE` but not `pods/resize` is also bypassed.
- **F4. Binding selectors.** A binding can combine
  `spec.matchResources.namespaceSelector` and `objectSelector`. The
  selectors must both match. Kubernetes automatically labels each namespace
  with its name at `kubernetes.io/metadata.name`. The object selector
  evaluates the incoming Pod labels and, on update, matches if either the
  old or new Pod matches. An empty selector matches everything. Each
  matching policy and binding combination is evaluated independently, so
  a service binding cannot narrow a broader binding already in effect.
  [MatchResources API](https://github.com/kubernetes/api/blob/v0.36.0/admissionregistration/v1/types.go#L554-L625)
  [Namespace name label](https://v1-36.docs.kubernetes.io/docs/concepts/overview/working-with-objects/namespaces/#automatic-labelling)
  [Multiple bindings](https://v1-36.docs.kubernetes.io/docs/reference/access-authn-authz/validating-admission-policy/#parameter-resources)

- **F5. CEL quantity library and guards.** Kubernetes CEL provides
  `quantity(string) -> Quantity`, `.isGreaterThan(<Quantity>)`,
  `.isLessThan(<Quantity>)` and `.compareTo(<Quantity>)`
  ([CEL docs](https://kubernetes.io/docs/reference/using-api/cel/#kubernetes-quantity-library)).
  `resources`, `requests`, `limits`, container `resources` and
  `initContainers` are optional fields/maps. Map key checks use
  `'cpu' in map`, not `has()` on an index; use `has()` only for field
  presence. A CEL evaluation error fails closed because
  `failurePolicy: Fail`, so guards and type-checking status must be tested.
- **F6. Kubernetes already checks requests <= limits.** Pod validation
  rejects a container whose requests exceed its limits. The policy keeps the
  comparison explicit for application containers and sidecars on creation,
  update and resize.
- **F7. Admission checks API requests.** Creating a binding leaves running
  Pods in place. Replacements and matched updates are evaluated. Removing
  the last matching binding ends enforcement for subsequent requests.

- **F8. Evaluation is in the API server.** No webhook Service, TLS
  certificate, controller Deployment or CRD is added. The API server in prod
  runs on the Talos control plane. VAP is evaluated after built-in Pod
  validation and before persistence.
- **F9. Kubernetes identifies native sidecars by container restart policy.**
  An entry in `spec.initContainers` with `restartPolicy: Always` keeps running
  alongside application containers. This feature is enabled by default
  since Kubernetes 1.29 and stable since 1.33, so it is available on the
  k3s 1.32 sandbox and Kubernetes 1.36 prod cluster.
  [Kubernetes 1.36 sidecar documentation](https://v1-36.docs.kubernetes.io/docs/concepts/workloads/pods/sidecar-containers/#sidecar-containers-in-kubernetes)

- **F10. Pocket ID render verified.** The `platform-pocket-id` Application
  uses upstream `app-template` 4.6.2. A local Helm render of the current
  [Pocket ID values](../../argocd/apps/pocket-id/values.yaml) with the
  binding example below produced a cluster-scoped Binding and a Deployment
  whose Pod template carries `app.kubernetes.io/name: platform-pocket-id`.
  All four resource fields were present on the main container. The pinned
  chart uses the v4 `rawResources` shape.
  [Application row](../../argocd/config/features.yaml)
  [app-template v4 format](https://bjw-s-labs.github.io/helm-charts/docs/app-template/upgrades/4-to-5/#rawresources-restructure)

#### Live prod namespace and workload baseline

Read-only inventory on the owner's prod cluster (`admin@homelab-talos`,
Kubernetes `v1.36.0`, Talos) on 2027-01-01: **29 namespaces, 90 Pods, 59
workload controller objects** (Deployments, StatefulSets, DaemonSets,
CronJobs). The cluster has **no** `ValidatingAdmissionPolicy`, no
`ValidatingAdmissionPolicyBinding`, no ResourceQuota, no LimitRange, no
Kyverno/Gatekeeper CRDs, and no namespace has label
`resource-policy=enforce-resources`.

The inventory used the original rule, which required all four fields with
requests <= limits on every `containers` and `initContainers` entry in live
Pods and workload templates. The counts below reflect that rule. Apply the
[amended scope](#amendment-2027-01-01-container-scope) when using the inventory
to plan rollout.

**Live-compliant namespaces (8)**

| Namespace | Live Pods | Templates/workloads | Namespace owner in repo | Evidence |
| --- | --- | --- | --- | --- |
| `arc-systems` | 1/1 compliant | 1 Deployment (`gha-rs-controller`) | Terraform `terraform/gha-runners.tf` | all fields set |
| `atuin` | 1/1 compliant | Deployment `app-atuin` | Argo root `argocd/bootstrap/namespaces.yaml` (wave -1, `Prune=false,Delete=false`) | all fields set; legacy `terraform/atuin.tf` is gated off |
| `coder` | 1/1 compliant | Deployment `coder` | Terraform `terraform/coder.tf` | all fields set |
| `eso-sops-provider-system` | 1/1 compliant | Deployment `eso-sops-provider` | Terraform `terraform/eso-sops-provider.tf` | all fields set |
| `jellyfin` | 1/1 compliant | Deployment `app-jellyfin` | Terraform `terraform/jellyfin.tf` | all fields set |
| `plex` | 1/1 compliant | Deployment `app-plex` | Terraform `terraform/plex.tf` | all fields set |
| `pocket-id` | 1/1 compliant | Deployment `platform-pocket-id` | Terraform `terraform/pocket-id.tf` | all fields set |
| `vaultwarden` | 13/13 compliant | 8 objects: Deployment plus CronJob/Jobs | Terraform `terraform/vaultwarden.tf` | includes backup CronJob and its Job Pods; all fields set |

The owner selected `arc-systems`, `eso-sops-provider-system`, `pocket-id`,
`argocd`, `cnpg-system`, `sops` and `external-secrets` for phase 1.
The four critical services with resource gaps need a verified rollout
before their bindings are enabled. The other five compliant namespaces
remain later targets.

**System namespaces excluded from binding targets**

- `kube-system` has 14/14 non-compliant Pods: Talos static
  `kube-apiserver`, `kube-controller-manager` and `kube-scheduler` (owned by
  Node, no limits), CoreDNS (missing `limits.cpu`), metrics-server (missing
  both limits), flannel (init `install-config` has nothing; main container
  missing limits), kube-proxy (missing limits). Static control-plane Pods
  cannot be made compliant through a workload template.
- `kube-public` and `kube-node-lease` are empty system namespaces. Do not
  target these namespaces or `kube-system` with service bindings.

**Namespaces empty or scaled to zero in the baseline**

- `default`, `coder-workspaces`, `platform-system`: no Pods and no workload
  objects.
- `arc-runners`: no current Pods, but the live AutoscalingRunnerSet template
  for `gha-runners` has initContainer `init-dind-externals` with no resources
  (runner/dind containers met the original rule). Recheck the rendered
  template under the amended scope before enabling a binding.
- `cursor-agents`: StatefulSet `cursor-agent-prod` is scaled to 0; its
  initContainer `fix-workspace-ownership` has no resources. Recheck the
  template under the amended scope before enabling a binding.

**Resource gaps found under the original rule**

| Namespace | Non-compliant now | Where the gap lives / blocker |
| --- | --- | --- |
| `argocd` | 6/6 Pods and templates BestEffort: application-controller, applicationset-controller, notifications-controller, redis, repo-server (+ init `copyutil`), server | Terraform `helm_release.argocd` (chart `argo-cd` 9.3.7, `create_namespace = true`, inline values in `terraform/argocd.tf`). Set resources for covered containers and verify rollout before enabling the phase 1 binding. |
| `external-secrets` | 3/3 Pods BestEffort: controller, cert-controller, webhook | Terraform `terraform/external-secrets.tf` chart 3.0.0, `create_namespace = true`, no values yet. Add component resources in the chart values. Phase 1 critical (owner update 2027-01-01): verify the resource rollout before enabling the binding. |
| `sops` | 1/1 Pod BestEffort: sops-secrets-operator | Terraform `terraform/sops-secrets-operator.tf` chart 0.22.0; values exist but no resources. Phase 1 critical (owner update 2027-01-01): verify the resource rollout before enabling the binding. |
| `cnpg-system` | 1/1 Pod BestEffort: platform-cnpg-operator manager | Argo app `platform-cnpg-operator`, chart `cloudnative-pg` 0.29.0; `argocd/platform/cnpg-operator/values.yaml` is `{}`. Namespace is currently Argo-created. Phase 1 critical (owner update 2027-01-01): verify the resource rollout before enabling the binding. |
| `postgresql` | 2/2 Pods: `postgresql-1` and initdb Job; bootstrap-controller init and postgres/initdb containers all BestEffort | Argo app `platform-cnpg-cluster-helm`, chart `cluster` 0.8.1; `argocd/platform/cnpg-cluster/values.yaml` has no `cluster.resources`. CNPG v1.30.0 applies `Cluster.Spec.Resources` to the postgres containers and bootstrap init (`pkg/specs/containers.go:45`) and to the initdb Job container (`pkg/specs/jobs.go:385`). Namespace is Terraform-owned (`terraform/postgresql.tf`). |
| `t3-relay` | 1/2 Pods: app-t3-relay is compliant; CNPG `t3-relay-db-1` is BestEffort | `argocd/apps/t3-relay/values.yaml` `rawResources.db` CNPG Cluster lacks resources. Namespace is Terraform-owned (`terraform/t3-relay.tf`). |
| `reloader` | 1/1 Pod missing only `limits.cpu` | Argo app `platform-reloader`, `argocd/platform/reloader/values.yaml` `reloader.deployment.resources` has requests and memory limit only. Namespace is Argo-created. |
| `pocket-id-operator-system` | 1/1 Pod missing only `limits.cpu` | Argo app `platform-pocket-id-operator`, `argocd/platform/pocket-id-operator/values.yaml` has no resources for the operator container. Namespace is Argo-created. |
| `homepage` | 1/1 Pod BestEffort | `argocd/apps/homepage/deployment.yaml` has no `resources` block. Namespace is Terraform-owned (`terraform/homepage.tf`). |
| `platform-apps` | 4/17 Pods non-compliant; 4/14 templates: onetimesecret init `wait-valkey` (all missing); forgejo init `init-directories`, `init-app-ini`, `configure-gitea` (limits missing); hermes-leader init `seed-config` (all missing); verdaccio init `wait-s3` and main container (missing `limits.cpu`) | App values in `argocd/apps/onetimesecret`, `argocd/apps/forgejo`, `argocd/apps/hermes-agent` and `helm/charts/verdaccio`. Shared namespace, always on (`terraform/namespaces.tf`). Fix Verdaccio's main container and any sidecar gaps found on recheck before enabling the affected service binding. |
| `cloudflare-operator-system` | 1/2 Pods: controller-manager compliant; Deployment `homelab-public` (cloudflared) BestEffort | **Blocker:** cloudflare-operator v0.14.0 creates the cloudflared Deployment from `ClusterTunnel` (`helm/charts/cloudflare-public-edge/templates/clustertunnel.yaml`). The v1alpha2 CRD has no pod template or resources field, and `internal/controller/generic_tunnel_reconciler.go` `deploymentForTunnel` hardcodes the container without resources. A manual patch is reconciled away. Defer enforcement on `homelab-public` until resources can be configured. The controller-manager can bind separately. Namespace is Terraform-owned (`terraform/cloudflare.tf`). |
| `tailscale-system` | 18/18 Pods non-compliant: Deployment `operator`, Deployment `nameserver`, 16 proxy StatefulSets (`tailscale` container missing limits; `sysctler` init missing all where present) | Operator: `operatorConfig.resources` exists in the Tailscale Helm chart and is unset in `terraform/tailscale.tf`. Proxies: ProxyClass CRD exposes `spec.statefulSet.pod.tailscaleContainer.resources` and `spec.statefulSet.pod.tailscaleInitContainer.resources`; no ProxyClass exists in the repo yet. **Blocker:** `nameserver` is created by the operator from DNSConfig `ts-dns` (`terraform/tailscale-dns.tf`); the live DNSConfig CRD schema `spec.nameserver.pod` exposes affinity, nodeSelector, tolerations and imagePullSecrets but **no resources field** (checked on the live CRD, 2027-01-01). Defer enforcement on `nameserver` until resources can be configured. The operator and proxies can bind separately after their resource fixes. |
| `local-path-storage` | 1/1 Pod BestEffort (`local-path-provisioner`) | No manifest in this repo; live Deployment has no Helm/Argo ownership (client-side apply), managed by the cluster provisioning outside this repo. Critical for CNPG PVCs. Fix and verify resources in the owning provisioning config before enabling its binding. |

#### Binding ownership and deletion

- The namespace name selector works for namespaces created by Terraform,
  Helm or Argo CD. Binding a service requires no change to namespace
  ownership or existing Pod Security Admission labels.
- The ApplicationSet sets `preserveResourcesOnDeletion: true`. The generated
  Application had no resources finalizer in the 2027-01-01 live check.
  A binding can remain after its Application is deleted. Keep the owning
  Application active until it has pruned the binding from Git, or use the
  documented break-glass deletion path if the binding is already orphaned.
  [ApplicationSet lifecycle](../../argocd/bootstrap/applicationset.yaml)

#### Required implementation checks

- **Edition gate:** native Kubernetes stable API since 1.30, no paid tier or
  license. Prod `v1.36.0` and k3d `v1.32.5` qualify (F1).
- **Reloader (ADR-015):** out of scope. This decision adds no workload, Pod,
  Secret or ConfigMap mount and no Reloader annotation. VAP and Binding are
  evaluated by the API server.
- **Files added to a pod:** none.
- **Database / one URI:** not applicable. No database or connection string.
- **OIDC / Pocket ID:** not applicable. No user login, UI, group, client or
  `*-oidc` Secret; evaluated and not needed.
- **Network path:** not applicable. Enforcement is in kube-apiserver
  admission; no Service, Ingress, NetworkPolicy, tailnet path or TLS
  termination is added.
- **Published binary or image:** none; no license or digest path to record.
- **Swapping a source:** not applicable; no secret/config/data source moves.

## Options

### Mechanism

- **A. Native `ValidatingAdmissionPolicy` + binding (chosen by owner).**
  In-process CEL at the API server, no extra controller, webhook, TLS
  certificate or CRD (F1, F8). Cost: CEL must guard optional fields carefully
  because `failurePolicy: Fail` (F5); `pods` and subresources need explicit
  rule choices (F3, Q1).
- B. LimitRange. It is namespace-scoped and can default missing requests and
  limits or enforce min/max. Its defaulting applies to containers across the
  namespace. The policy needs to select application containers and sidecars
  and deny missing fields on those containers. **Rejected.**
- C. ResourceQuota. It enforces aggregate namespace budgets/capacity and can
  interact with requests/limits, but it is not a per-container completeness
  policy. **Rejected.**
- D. Kyverno or Gatekeeper. Requires a new controller, CRDs and admission
  webhooks with availability/certificate failure modes; neither is installed
  on prod. **Rejected.**
- E. Custom `ValidatingAdmissionWebhook`. Adds a Service, TLS/cert rotation
  and webhook availability risk, and recreates what VAP provides natively.
  **Rejected.**
- F. CI or manifest lint only. Catches committed Helm values, not live manual
  Pods, controller/operator-created Pods or future drift. It can complement
  the policy but cannot guarantee admission. **Rejected as the mechanism.**
- G. Status quo. No runtime guarantee; BestEffort Pods remain possible.
  **Rejected.**

### Mutation coverage

- **A (chosen by owner):** `pods` `CREATE`+`UPDATE` and `pods/resize`
  `UPDATE`. Closes the in-place resize bypass (F3). Cost: updating metadata
  on an existing non-compliant Pod is denied until the Pod is compliant.
  Ephemeral containers are outside the policy scope.
- B: A plus `pods/ephemeralcontainers` `UPDATE`, with resources required on
  each debug container. This would deny debug containers because Kubernetes
  disallows resource settings on ephemeral containers.
  [Ephemeral container constraints](https://v1-36.docs.kubernetes.io/docs/concepts/workloads/pods/ephemeral-containers/#understanding-ephemeral-containers)
- C: `pods` `CREATE` only. Lowest blast radius for metadata/labels on existing
  Pods, but leaves `pods/resize` and update paths open (F3).

### Binding delivery

- **One shared policy and one binding per service (amendment).** Each
  binding lives with the app that deploys its Pods. The platform
  Application keeps only those whose app cannot carry one. Each service
  gets independent enforcement and rollback. Each binding needs tested Pod
  selectors and one Git owner.
- **One binding for all Pods in opted-in namespaces (original decision).**
  A namespace label is a simple switch, but does not distinguish unrelated
  applications, operators or generated Pods in a shared namespace.
- **Policy and binding in every Helm subchart.** Teams could vary the CEL
  independently. That would duplicate the shared rule across cluster-scoped
  objects and tie policy upgrades to unrelated chart releases. A binding-only
  subchart can reuse the central policy where parent charts already consume
  common dependencies. Pocket ID's pinned chart can render the binding from
  its existing values.
  [Helm subcharts](https://helm.sh/docs/chart_template_guide/subcharts_and_globals/)

## Amendment (2027-01-01): container scope

The owner narrowed the check to all entries in `spec.containers` and native
sidecars in `spec.initContainers` with `restartPolicy: Always`. Ordinary init
containers complete before the application starts. Their requests still
contribute to scheduling, so size them when the initialization workload needs
it. Missing resources on an ordinary init container do not block admission
or namespace rollout under this ADR.
[Kubernetes 1.36 init container documentation](https://v1-36.docs.kubernetes.io/docs/concepts/workloads/pods/init-containers/#resource-sharing-within-containers)

## Amendment (2027-01-01): service bindings

The amendment replaces the original blanket namespace binding with
independently managed service bindings. The original acceptance records the
native VAP decision and phase 1 targets. The service binding design extends
to all in-scope workloads in the inventory. A resource or selector gap delays
enforcement for the affected workload while other services can proceed.

### Original owner decisions (2027-01-01)

1. Cover Pod `CREATE` and `UPDATE`, plus `pods/resize` `UPDATE`. Keep
   `pods/ephemeralcontainers` outside the policy scope.
2. Keep the shared policy always enabled after adoption. The original
   `require-pod-resources-enforce` binding selects namespaces labeled
   `resource-policy: enforce-resources`. The proposed amendment changes
   this opt-in mechanism to explicit service bindings and stages the first
   policy sync separately from bindings.
3. Phase 1 includes `arc-systems`, `eso-sops-provider-system`, `pocket-id`,
   `argocd`, `cnpg-system`, `sops` and `external-secrets`. Fix and verify the
   four critical services with known resource gaps before enabling them.
4. Fix the local-path provisioner in its owning provisioning repository
   and verify it before opting it in.

[Accepted ADR text](https://forgejo.tailc64409.ts.net/vymarkov/homelab/src/commit/7910bdbd7c835f4571b7fa9eec6378604116f9f0/docs/decisions/ADR-060-pod-resource-admission-policy.md)

## Decision

1. **Mechanism.** The platform owns one `ValidatingAdmissionPolicy` named
   `require-pod-resources`. Each opted-in service has a uniquely named
   `ValidatingAdmissionPolicyBinding` that references it.

2. **Policy.** `failurePolicy: Fail`. Match `apiGroups: [""]`,
   `apiVersions: ["v1"]`, `scope: Namespaced`, and the resource/operation set
   chosen under Mutation coverage (`A`: `pods` with `CREATE` and `UPDATE`, plus
   `pods/resize` with `UPDATE`). Require `requests.cpu`, `requests.memory`,
   `limits.cpu` and `limits.memory` on every application container and
   sidecar, with requests <= limits. Sidecars declared in `spec.containers`
   use the same check as application containers. Filter `spec.initContainers`
   by container-level `restartPolicy: Always` before validating.

   The VAP evaluates the effective Pod spec. Kubernetes can default a
   missing request from its limit before validation.

   ```yaml
   apiVersion: admissionregistration.k8s.io/v1
   kind: ValidatingAdmissionPolicy
   metadata:
     name: require-pod-resources
   spec:
     failurePolicy: Fail
     matchConstraints:
       resourceRules:
         - apiGroups: [""]
           apiVersions: ["v1"]
           operations: ["CREATE", "UPDATE"]
           resources: ["pods"]
           scope: Namespaced
         - apiGroups: [""]
           apiVersions: ["v1"]
           operations: ["UPDATE"]
           resources: ["pods/resize"]
           scope: Namespaced
     variables:
       - name: containers
         expression: "has(object.spec.containers) ? object.spec.containers : []"
       - name: sidecars
         expression: >-
           has(object.spec.initContainers)
             ? object.spec.initContainers.filter(c, has(c.restartPolicy) && c.restartPolicy == 'Always')
             : []
     validations:
       - expression: >-
           variables.containers.all(c,
             has(c.resources)
             && has(c.resources.requests) && has(c.resources.limits)
             && 'cpu' in c.resources.requests && 'memory' in c.resources.requests
             && 'cpu' in c.resources.limits && 'memory' in c.resources.limits
             && !quantity(c.resources.requests['cpu']).isGreaterThan(quantity(c.resources.limits['cpu']))
             && !quantity(c.resources.requests['memory']).isGreaterThan(quantity(c.resources.limits['memory']))
           )
         message: "Every container must set cpu and memory requests and limits, and requests must not exceed limits."
       - expression: >-
           variables.sidecars.all(c,
             has(c.resources)
             && has(c.resources.requests) && has(c.resources.limits)
             && 'cpu' in c.resources.requests && 'memory' in c.resources.requests
             && 'cpu' in c.resources.limits && 'memory' in c.resources.limits
             && !quantity(c.resources.requests['cpu']).isGreaterThan(quantity(c.resources.limits['cpu']))
             && !quantity(c.resources.requests['memory']).isGreaterThan(quantity(c.resources.limits['memory']))
           )
         message: "Every sidecar must set cpu and memory requests and limits, and requests must not exceed limits."
   ```

   Wait for clean `status.typeChecking` and prove enforcement on k3d before
   enabling service bindings (T1–T4).

3. **Service selection.** Give every binding a cluster-unique name such as
   `require-pod-resources-pocket-id` and set `validationActions: [Deny]`.
   Pin the namespace with `kubernetes.io/metadata.name` and narrow the
   selection with stable labels on the target Pod templates. This applies to
   templates under Deployments, StatefulSets, Jobs and CronJobs, and to Pods
   generated by operators. Use separate bindings for independently managed
   workloads whose labels or readiness differ. Verify the rendered or
   generated Pod labels before applying `Deny`. If labels cannot safely
   distinguish the target from neighboring workloads, defer that binding
   until a stable selector is available. Keep the three system namespaces
   excluded.

   A Pod label selector is an explicit opt-in. Treat the configuration that
   sets target Pod labels as part of the binding contract. It cannot force
   admission checks on arbitrary Pods created without those labels.

   For Pocket ID, the block sits in
   [its values](../../argocd/apps/pocket-id/values.yaml) with
   `enabled: false`. The nested `spec.spec` is the pinned v4 chart's input
   shape. Enable it by setting `enabled: true` in a separate rollout
   revision after the shared VAP is ready. Production follows only when its
   pinned `argocd_code_revision` advances.

   ```yaml
   rawResources:
     resource-policy:
       enabled: false
       apiVersion: admissionregistration.k8s.io/v1
       kind: ValidatingAdmissionPolicyBinding
       forceRename: require-pod-resources-pocket-id
       spec:
         spec:
           policyName: require-pod-resources
           validationActions: [Deny]
           matchResources:
             namespaceSelector:
               matchLabels:
                 kubernetes.io/metadata.name: pocket-id
             objectSelector:
               matchLabels:
                 app.kubernetes.io/name: platform-pocket-id
   ```

4. **GitOps delivery.** The directory Application
   `platform-pod-resource-policy` at `argocd/platform/pod-resource-policy/`
   owns only the VAP; no binding lives there. Its row in
   [features.yaml](../../argocd/config/features.yaml) has
   `sourceKind: directory`, `sourcePath: argocd/platform/pod-resource-policy`,
   `namespace: platform-system`, `createNamespace: "false"`,
   `wave: "-10"` and `autoSync: "true"`.
   Verify the Argo project and controller allow the cluster-scoped VAP and
   Binding kinds. Run the sandbox implementation from its branch. Before
   merging implementation changes, pin production's `argocd_code_revision`
   to a revision without the new admission objects, following
   [ADR-055](ADR-055-pocket-id-v3-upgrade.md). After the owner gives the
   rollout go, advance to the policy-only revision. Confirm the VAP is ready
   and no resource policy binding exists before advancing to the Pocket ID
   binding revision. Keep the policy enabled after adoption. ApplicationSet
   waves alone do not gate this dependency, and a binding that references a
   missing VAP is ignored.
   [Binding API source](https://github.com/kubernetes/api/blob/v0.36.0/admissionregistration/v1/types.go#L435-L455)

   - **Rule: a binding lives with the app that deploys its Pods** (owner,
     2027-01-02). It stays off until its own rollout revision turns it on.
     Use the first home that fits:
     1. **Helm chart with an extra-object field:** the app's `values.yaml`
        behind `enabled: false`. On `app-template` that is
        `rawResources.<name>.enabled`. Forgejo `extraDeploy` and Coder
        `extraTemplates` use `resourcePolicy.enabled` and one list item that
        renders `resourcePolicy.binding`. A values file that replaces that
        list repeats the item (Forgejo `values-backup.yaml`).
     2. **Local chart in `helm/charts/`:** a `resource-policy-binding.yaml`
        template gated on `resourcePolicy.enabled: false` (Verdaccio, and
        `cloudflare-public-edge` for cloudflared). Bump the chart version.
     3. **Kustomize directory:** `resource-policy-binding.yaml` next to the
        manifests, listed in its `kustomization.yaml` only when enabled
        (Homepage, Cloudflare operator). Keep `namespace` and `namePrefix`
        transformers away from the cluster-scoped binding; the Cloudflare
        operator overlay sits in `operator/` for that.
     4. **Values built by an ApplicationSet:** when the template sets the
        list itself, it renders the binding from a flag in the app's own
        generator file (Hermes roster `resourcePolicy: "false"`).
     5. **Upstream chart without an extra-object field:** a wrapper chart
        in `helm/charts/<app>/` whose only dependency is the pinned upstream
        chart, vendored as `charts/*.tgz` with its `Chart.lock`, plus a
        `resource-policy-binding.yaml` template gated on
        `resourcePolicy.enabled: false`. The row sets `chartPath` instead of
        `chartRepo` and `chartVersion`, and the upstream values move under
        the dependency key in the app's `values.yaml` (ARC controller and
        scale set, CNPG operator, CNPG `cluster` for PostgreSQL, Reloader,
        Pocket ID operator). An upstream upgrade changes the dependency
        version, reruns `helm dependency update` and bumps the wrapper
        version; Renovate's `helmv3` manager does all three. A guard in
        `scripts/check-pod-resource-policy.sh` fails when `Chart.yaml`,
        `Chart.lock` and `charts/` disagree. Moving the ARC scale set changes its
        `actions.github.com/values-hash` annotation once, so the listener
        restarts once on migration.
     6. **Terraform installs the workload** (owner, 2027-01-02): the binding
        sits with its `helm_release` or module and turns on when the module
        variable `pod_resource_policy_bindings` names the service. Terraform
        applies outside the pinned Argo revision that gates production.
        - Argo CD and External Secrets: their charts' `extraObjects`, in
          `terraform/helm-values/<release>-resource-policy.yaml`, added to
          the release values only when named.
        - SOPS Secrets Operator, ESO SOPS provider and the Tailscale operator:
          wrapper charts as in home 5 (`helm/charts/<release>/`), installed by
          `helm_release` from the local path with values under the dependency
          key. The Tailscale wrapper carries three bindings (`operator`,
          `proxy`, `nameserver`) and pins the operator chart, which
          Terraform left unpinned before (1.102.4, the production version).
        - Cursor agent: a `kubernetes_manifest` in its module. A binding is
          a built-in API kind, so the CRD ordering of ADR-003 does not apply.
   - **No platform-owned bindings.** `argocd/platform/pod-resource-policy/`
     holds only the VAP, and `scripts/check-pod-resource-policy.sh` fails if
     a `bindings/` directory returns. local-path-provisioner is installed
     outside this repo (k3s or Talos), so its binding belongs with that
     provisioning config, not here.
   - **One owner per binding:** Record the owning Application, namespace,
     Pod selectors and scoped workloads before rollout. For a transfer,
     prune the previous owner and verify the resource is gone before the
     new owner syncs it. A missing binding during transfer leaves the target
     temporarily outside enforcement.

5. **Coverage and rollout.** First sync the policy without any bindings.
   Recheck the original inventory against the current container scope. For
   each service, fix covered containers and verify their Pod replacements
   before enabling its binding. Confirm the selector excludes neighboring
   services, then verify a compliant replacement and a denied
   non-compliant sandbox Pod. Production phase 1 requires a separate go.

   | Rollout group | Argo-delivered bindings | Terraform-owned bindings (`pod_resource_policy_bindings`) and activation gates |
   | --- | --- | --- |
   | Phase 1 pilot | Pocket ID first, using the values example above. The ARC controller through its wrapper chart; if an ARC listener is present, verify its separate selector and resources before enabling `resourcePolicy.listener`. | ESO SOPS provider. |
   | Phase 1 critical | The CNPG operator through its wrapper chart. | Argo CD, External Secrets and SOPS Secrets Operator. Verify the resource fixes before enforcement. Include the Argo CD `argocd-redis-secret-init` Helm hook in render and upgrade checks and set `redisSecretInit.resources` if it matches the binding. |
   | Later workloads already compliant in the baseline | Atuin, Jellyfin, Plex and Vaultwarden through their `app-template` values, and Coder through `extraTemplates`. Include Vaultwarden's Jobs and backup CronJob in selector tests. Verify current coverage before enabling any of these bindings. | — |
   | Later workloads requiring a separate check | OneTimeSecret, the T3 Relay application and its database (`rawResources.resource-policy-db`) through their `app-template` values; Forgejo through `extraDeploy`; Homepage through its `kustomization.yaml`; Verdaccio through its chart; the Hermes leader through its roster file; PostgreSQL and its initdb Job, Reloader, the Pocket ID operator and ARC runner Pods through their wrapper charts. The Forgejo binding leaves the opt-in backup CronJob unselected. Verify representative Pods for scaled-to-zero workloads. | The Cursor agent StatefulSet. local-path-provisioner is outside this repo: fix and bind it in its provisioning config. |
   | Networking workloads | Cloudflare operator through its `kustomization.yaml`; `homelab-public` cloudflared through the `cloudflare-public-edge` chart. | Tailscale operator, proxies and DNS nameserver. Give each a separate binding. DNS nameserver and cloudflared need supported resource configuration before enforcement. |

   For Hermes, the roster ApplicationSet renders the binding because it
   sets `valuesObject.extraResources` itself. For
   `platform-cnpg-cluster-helm`, verify the live Cluster and Pods after
   applying resources. Its Argo Application ignores `.spec.resources` in
   the diff, so explicitly sync the Application if a resource-only edit
   leaves it marked Synced.
   [Hermes roster](../../argocd/bootstrap/hermes-roster-applicationset.yaml)
   [CNPG ApplicationSet rule](../../argocd/bootstrap/applicationset.yaml)

   Empty namespaces remain available for future service bindings once
   workloads and Pod labels exist. The system namespaces `kube-system`,
   `kube-public` and `kube-node-lease` stay excluded.

6. **Rollback and migration from the original design.** Remove the target
   binding from its owning values or manifest and sync with prune. Verify
   that the binding is gone and that no other binding still matches the
   target. If Argo CD cannot sync, including when a binding prevents its
   own recovery, use independent cluster-admin access to delete the
   offending binding in the affected cluster. Remove it from Git and
   ensure the corrected revision is available before allowing its owning
   Application to sync again, so self-heal cannot restore it. The same
   direct deletion applies to orphaned bindings. For full removal, prune
   every binding first. Remove the VAP from Git, disable reconciliation
   for the now-empty policy Application, then explicitly delete the VAP.
   The ApplicationSet leaves Argo's automatic prune-to-empty protection
   enabled. Removing admission objects leaves running Pods and PVCs intact.
   [Argo CD automatic pruning](https://argo-cd.readthedocs.io/en/stable/user-guide/auto_sync/#automatic-pruning-with-allow-empty-v18)

   If the original `require-pod-resources-enforce` binding was installed,
   inventory its matching namespaces before migration. Install and verify
   replacement service bindings for ready targets, then prune the old
   binding. Its `Deny` continues to apply until it is pruned, even when a
   narrower binding also matches. Record the legacy matches that lose
   coverage. After pruning the old binding, remove its
   `resource-policy: enforce-resources` labels from their Git owners.
   Verify no broad matching binding remains before relying on individual
   activation or rollback.

7. **Implementation touchpoints.** Add the central Application and VAP,
   either a values entry or a platform manifest for each enabled service,
   and render checks for unique names, policy references and precise
   selectors. Changes in `platform-apps` follow the
   [shared namespace checklist](../agents/shared-namespaces.md). Reloader,
   Pod files, credentials, database connections, OIDC, networking and
   published images are outside this change; see the implementation checks
   above.

## Consequences

- An individual service can opt in while neighboring workloads keep their
  current admission behavior. Cluster-scoped bindings make ownership and
  rollout order part of the platform contract.
- A binding enabled too early can block replacement Pods, new Job Pods or
  matching updates. A Deployment, CronJob or operator object can reconcile
  while its Pods are denied. Check ReplicaSet and Job creation events when
  diagnosing a rollout.
- Opt-in selectors depend on Pod labels. Compare old and new rendered Pod
  templates on chart upgrades, and check generated Pods as well as source
  resources. Keep deliberate coverage for Jobs, backup Pods and operator
  workloads.
- With `failurePolicy: Fail`, CEL evaluation errors can reject matching API
  requests. The sandbox and type-check gates precede activation. Requests
  for `pods/resize` and metadata updates also match the policy.
- A blocked generated workload can be deferred on its own. Tailscale's
  DNSConfig nameserver and cloudflared need supported resource configuration
  before enforcing their own bindings.

## Test plan

Run on the reused k3d sandbox with
[`testing-app-changes`](../../.agents/skills/testing-app-changes/SKILL.md).
Production verification follows a separate owner go.

- **T1. Shared policy.** Sync the VAP with zero bindings. Wait for
  `status.typeChecking` and check that it has no expression warnings.
  Confirm `failurePolicy: Fail`, exact Pod and resize rules, no new webhook
  or CRD, and that a non-compliant Pod can still be created in the sandbox.
- **T2. CEL matrix.** In direct CEL tests, check each missing field on
  application containers and native sidecars. In Kubernetes admission
  tests, verify a limit without a request is admitted when Kubernetes
  defaults the request. Deny a missing limit and a case with neither
  value. Check CPU/memory requests above limits, equivalent quantities
  (`500m` and `0.5`, `1Gi` and `1024Mi`), scientific notation and a
  missing limit in one of several containers.
  Admit a compliant Pod with no init containers and one with a conventional
  init container without resources. In a mixed Pod, deny a native sidecar
  missing a limit and admit the Pod after fixing it.
  [Kubernetes request defaulting](https://v1-36.docs.kubernetes.io/docs/concepts/configuration/manage-resources-containers/#requests-and-limits)
- **T3. Mutation coverage.** On a sandbox exposing `pods/resize`, deny a
  non-compliant resize and admit a compliant resize. Check metadata updates
  on existing matching non-compliant Pods, deletion and `kubectl debug`.
  Check an update that changes the target label on a matching Pod, which
  still matches when the old object has the label. Use a sandbox version
  supporting resize if the reused k3d cluster does not expose it.
- **T4. Selector isolation and rollback.** Render the pinned Pocket ID
  example and a Terraform-owned binding with the expected Pod labels. In
  k3d, deny a non-compliant Pod only when both selectors match. Check
  a neighbor Pod in the same namespace and an identically labeled Pod in
  a different namespace. Prune the target binding and verify a later Pod
  request is admitted while a second service stays enforced. Test that a
  broader binding still denies requests until pruned if migrating from the
  original design.
- **T5. Workload coverage.** For each service in the rollout table, record
  its binding owner, namespace, selector, matched Pod groups and any
  deliberate deferral. Check actual Pods and templates from Deployment,
  StatefulSet, Job/CronJob, ARC, CNPG, Tailscale and Cloudflare. Include
  CNPG's initdb Job and Vaultwarden's backups. Check a matching controller
  with a bad native sidecar fails to create Pods, and a matching Job with a
  resource-less conventional init container completes. Confirm each enabled
  binding excludes system namespaces.
- **T6. Argo lifecycle.** Verify Argo-delivered and Terraform-owned
  bindings sync with one owner each. Prune a binding from its source while
  its Application is active. In the sandbox, test both an orphaned binding
  and a binding that prevents Argo CD recovery. Use independent cluster
  access for the recovery and verify the corrected Git revision prevents
  recreation. In the full removal test, verify all bindings are gone
  before deleting the VAP and that it stays deleted.
- **T7. Production gate.** After approval, sync the policy-only revision
  and verify that the shared VAP is ready with zero bindings referencing it.
  Advance to Pocket ID first and check ready Pods and label coverage.
  Roll out the remaining phase 1 services with resources-first gates,
  recording readiness, binding ownership, selected Pod groups and
  unmatched neighbors. Verify rollback of one service and confirm the
  other bindings remain active. Record deferred services and the specific
  selector or resource configuration required to enable each.
