# ADR-060: Require CPU and memory requests and limits for Pods with ValidatingAdmissionPolicy

- Status: Accepted (owner, 2027-01-01)
- Date: 2027-01-01
- Deciders: owner
- Related:
  - [ADR-003](ADR-003-two-command-platform-bootstrap.md) (platform components in Terraform, day-2 apps through Argo CD)
  - [ADR-015](ADR-015-stakater-reloader.md) (Reloader; out of scope here, see Decision)
  - [ADR-019](ADR-019-shared-platform-namespaces.md) (`platform-apps` and `platform-system` namespace rules)
  - [ADR-033](ADR-033-prefer-git-over-runtime-scripts.md) (committed Git state over runtime `kubectl`/`patch` changes)
  - [ADR-036](ADR-036-cloudflare-operator-atuin-public.md) (cloudflare-operator; its generated Deployment is a phase 2 blocker)
  - [ADR-037](ADR-037-pocket-id-operator.md) (pocket-id-operator; values gap in phase 2)

## Context

Owner intake (2027-01-01):

1. **Goal:** deny Pods in selected namespaces unless every `containers` and
   `initContainers` entry sets all four values: `requests.cpu`,
   `requests.memory`, `limits.cpu`, `limits.memory`; and requests are not
   greater than limits.
2. **Mechanism (fixed):** a native Kubernetes `ValidatingAdmissionPolicy`
   (VAP) plus a `ValidatingAdmissionPolicyBinding`, written in CEL. Not
   Kyverno, Gatekeeper, LimitRange or ResourceQuota.
3. **Enforcement shape:** `failurePolicy: Fail`, `validationActions: [Deny]`,
   and a namespace selector on label `resource-policy: enforce-resources`.
4. **Delivery:** cluster-scoped policy and binding managed through GitOps by
   an Argo CD platform Application.
5. **Gate:** this ADR stays `Proposed`; implementation starts only after owner
   review and an explicit go. No production cluster change is made from the
   ADR PR.

The motivation is runtime enforcement: a template lint or an optional chart
default cannot stop a controller, an operator or a human from creating a
BestEffort Pod. The label makes enforcement opt-in per namespace and is the
immediate rollback switch.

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
- **F4. Namespace selector placement.** `namespaceSelector` is accepted on
  the policy `spec.matchConstraints` or on the binding
  `spec.matchResources`. Putting it on the binding keeps the policy reusable
  and makes the namespace label the switch that enables enforcement. The
  binding selector matches the namespace of the incoming Pod.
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
  comparison explicit because the owner's rule requires it and because the
  policy should be self-contained in its message and behavior; it also covers
  `initContainers` and future resize updates uniformly.
- **F7. Existing Pods are not retroactively changed.** Admission policies act
  on new API requests only. Adding a namespace label does not delete or
  mutate running Pods; their replacements, restarts, new ReplicaSet Pods and
  job Pods are checked. Removing the label stops matching for subsequent
  requests.
- **F8. Evaluation is in the API server.** No webhook Service, TLS
  certificate, controller Deployment or CRD is added. The API server in prod
  runs on the Talos control plane. VAP is evaluated after built-in Pod
  validation and before persistence.

#### Live prod namespace and workload baseline

Read-only inventory on the owner's prod cluster (`admin@homelab-talos`,
Kubernetes `v1.36.0`, Talos) on 2027-01-01: **29 namespaces, 90 Pods, 59
workload controller objects** (Deployments, StatefulSets, DaemonSets,
CronJobs). The cluster has **no** `ValidatingAdmissionPolicy`, no
`ValidatingAdmissionPolicyBinding`, no ResourceQuota, no LimitRange, no
Kyverno/Gatekeeper CRDs, and no namespace has label
`resource-policy=enforce-resources`.

Compliance below means: every current Pod, and every Pod template of every
Deployment, StatefulSet, DaemonSet, CronJob and Job, has all four CPU/memory
requests and limits on every `containers` and `initContainers` entry, with
requests <= limits. A missing `limits.cpu`, for example, is non-compliant
even when requests are present.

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

Owner phase 1 selection (2027-01-01): `arc-systems`,
`eso-sops-provider-system`, `pocket-id` and `argocd`. Owner update
(2027-01-01): the critical namespaces `cnpg-system`, `sops` and
`external-secrets` also join phase 1 as priority labels. `argocd`,
`cnpg-system`, `sops` and `external-secrets` are not in this compliant table;
their resources are fixed first, then they are labeled. The five other
compliant namespaces (`atuin`, `coder`, `jellyfin`, `plex`, `vaultwarden`)
remain unlabeled for now.

**Never label (system namespaces):**

- `kube-system` has 14/14 non-compliant Pods: Talos static
  `kube-apiserver`, `kube-controller-manager` and `kube-scheduler` (owned by
  Node, no limits), CoreDNS (missing `limits.cpu`), metrics-server (missing
  both limits), flannel (init `install-config` has nothing; main container
  missing limits), kube-proxy (missing limits). Static control-plane Pods
  cannot be made compliant through a workload template.
- `kube-public` and `kube-node-lease` are empty system namespaces. Do not
  label `kube-system`, `kube-public` or `kube-node-lease`.

**Deferred because empty or scaled to zero on prod (do not label in phase 1):**

- `default`, `coder-workspaces`, `platform-system`: no Pods and no workload
  objects.
- `arc-runners`: no current Pods, but the live AutoscalingRunnerSet template
  for `gha-runners` has initContainer `init-dind-externals` with no resources
  (runner/dind containers are compliant). Fix the template before labeling.
- `cursor-agents`: StatefulSet `cursor-agent-prod` is scaled to 0; its
  initContainer `fix-workspace-ownership` has no resources. Fix before
  labeling.

**Non-compliant namespaces and what blocks the label**

| Namespace | Non-compliant now | Where the gap lives / blocker |
| --- | --- | --- |
| `argocd` | 6/6 Pods and templates BestEffort: application-controller, applicationset-controller, notifications-controller, redis, repo-server (+ init `copyutil`), server | Terraform `helm_release.argocd` (chart `argo-cd` 9.3.7, `create_namespace = true`, inline values in `terraform/argocd.tf`). Requires values for every component; verify the chart exposes resources for the `copyutil` init container. Owner chose it for phase 1 (2027-01-01): fix resources and verify rollout before adding its label. |
| `external-secrets` | 3/3 Pods BestEffort: controller, cert-controller, webhook | Terraform `terraform/external-secrets.tf` chart 3.0.0, `create_namespace = true`, no values yet. Add component resources in the chart values. Phase 1 critical (owner update 2027-01-01): fix resources, verify rollout, then label. |
| `sops` | 1/1 Pod BestEffort: sops-secrets-operator | Terraform `terraform/sops-secrets-operator.tf` chart 0.22.0; values exist but no resources. Phase 1 critical (owner update 2027-01-01): fix resources, verify rollout, then label. |
| `cnpg-system` | 1/1 Pod BestEffort: platform-cnpg-operator manager | Argo app `platform-cnpg-operator`, chart `cloudnative-pg` 0.29.0; `argocd/platform/cnpg-operator/values.yaml` is `{}`. Namespace is currently Argo-created. Phase 1 critical (owner update 2027-01-01): fix resources, verify rollout, then label. |
| `postgresql` | 2/2 Pods: `postgresql-1` and initdb Job; bootstrap-controller init and postgres/initdb containers all BestEffort | Argo app `platform-cnpg-cluster-helm`, chart `cluster` 0.8.1; `argocd/platform/cnpg-cluster/values.yaml` has no `cluster.resources`. CNPG v1.30.0 applies `Cluster.Spec.Resources` to the postgres containers and bootstrap init (`pkg/specs/containers.go:45`) and to the initdb Job container (`pkg/specs/jobs.go:385`). Namespace is Terraform-owned (`terraform/postgresql.tf`). |
| `t3-relay` | 1/2 Pods: app-t3-relay is compliant; CNPG `t3-relay-db-1` is BestEffort | `argocd/apps/t3-relay/values.yaml` `rawResources.db` CNPG Cluster lacks resources. Namespace is Terraform-owned (`terraform/t3-relay.tf`). |
| `reloader` | 1/1 Pod missing only `limits.cpu` | Argo app `platform-reloader`, `argocd/platform/reloader/values.yaml` `reloader.deployment.resources` has requests and memory limit only. Namespace is Argo-created. |
| `pocket-id-operator-system` | 1/1 Pod missing only `limits.cpu` | Argo app `platform-pocket-id-operator`, `argocd/platform/pocket-id-operator/values.yaml` has no resources for the operator container. Namespace is Argo-created. |
| `homepage` | 1/1 Pod BestEffort | `argocd/apps/homepage/deployment.yaml` has no `resources` block. Namespace is Terraform-owned (`terraform/homepage.tf`). |
| `platform-apps` | 4/17 Pods non-compliant; 4/14 templates: onetimesecret init `wait-valkey` (all missing); forgejo init `init-directories`, `init-app-ini`, `configure-gitea` (limits missing); hermes-leader init `seed-config` (all missing); verdaccio init `wait-s3` and main container (missing `limits.cpu`) | App values in `argocd/onetimesecret`, `argocd/forgejo`, `argocd/apps/hermes` roster, `helm/charts/verdaccio` (each app's owning values). Shared namespace, always on (`terraform/namespaces.tf`). Fix all four before labeling. |
| `cloudflare-operator-system` | 1/2 Pods: controller-manager compliant; Deployment `homelab-public` (cloudflared) BestEffort | **Blocker:** cloudflare-operator v0.14.0 creates the cloudflared Deployment from `ClusterTunnel` (`helm/charts/cloudflare-public-edge/templates/clustertunnel.yaml`). The v1alpha2 CRD has no pod template or resources field, and `internal/controller/generic_tunnel_reconciler.go` `deploymentForTunnel` hardcodes the container without resources. A manual patch is reconciled away. Leave unlabeled until the operator supports resources or the tunnel is managed differently. Namespace is Terraform-owned (`terraform/cloudflare.tf`). |
| `tailscale-system` | 18/18 Pods non-compliant: Deployment `operator`, Deployment `nameserver`, 16 proxy StatefulSets (`tailscale` container missing limits; `sysctler` init missing all where present) | Operator: `operatorConfig.resources` exists in the Tailscale Helm chart and is unset in `terraform/tailscale.tf`. Proxies: ProxyClass CRD exposes `spec.statefulSet.pod.tailscaleContainer.resources` and `spec.statefulSet.pod.tailscaleInitContainer.resources`; no ProxyClass exists in the repo yet. **Blocker:** `nameserver` is created by the operator from DNSConfig `ts-dns` (`terraform/tailscale-dns.tf`); the live DNSConfig CRD schema `spec.nameserver.pod` exposes affinity, nodeSelector, tolerations and imagePullSecrets but **no resources field** (checked on the live CRD, 2027-01-01). Do not label until the nameserver can be given resources (upstream support or a different supported configuration). Keep the existing PSA privileged labels when adding any label here. |
| `local-path-storage` | 1/1 Pod BestEffort (`local-path-provisioner`) | No manifest in this repo; live Deployment has no Helm/Argo ownership (client-side apply), managed by the cluster provisioning outside this repo. Critical for CNPG PVCs. Owner question 4. |

#### Namespace ownership and label placement

- Terraform owns `kubernetes_namespace_v1` for `platform-apps`,
  `platform-system`, `argocd-backup`, `cloudflare-operator-system`, `coder`,
  `coder-workspaces`, `eso-sops-provider-system`, `homepage`, `jellyfin`,
  `plex`, `pocket-id`, `postgresql`, `sops`, `t3-relay`, `vaultwarden`,
  `garage`, `arc-systems`, `arc-runners`; `external-secrets` and
  `tailscale-system` are Helm-created namespaces with `create_namespace =
  true`, and `tailscale-system` already has a sibling `kubernetes_labels`
  resource for PSA (`terraform/tailscale.tf`).
- `atuin` is owned by the Argo root app in
  `argocd/bootstrap/namespaces.yaml` (wave -1, `Prune=false,Delete=false`).
- `cnpg-system`, `reloader` and `pocket-id-operator-system` are currently
  created by the ApplicationSet's default `CreateNamespace=true`; there is no
  Terraform namespace resource or root manifest for them. To label them
  deterministically, move their Namespace objects into
  `argocd/bootstrap/namespaces.yaml` (with `Prune=false,Delete=false`) and set
  `createNamespace: "false"` on their rows.
- The ApplicationSet sets `preserveResourcesOnDeletion: true` on the
  ApplicationSet, and a generated Application carries no
  `resources-finalizer.argocd.argoproj.io` (live check, 2027-01-01). Removing
  the row or deleting the Application does **not** delete cluster-scoped
  VAP/Binding objects. Removing the namespace label is the fast rollback;
  deleting the objects needs an explicit source prune or `kubectl delete`.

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
  limits, or enforce min/max; defaulting hides missing fields rather than
  requiring every field explicitly, and it does not express "all four on
  every container and initContainer". **Rejected.**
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

### Mutation coverage (open question 1)

- **A (recommended):** `pods` `CREATE`+`UPDATE` and `pods/resize`
  `UPDATE`. Closes the in-place resize bypass (F3). Cost: updating metadata
  on an existing non-compliant Pod is denied until the Pod is compliant;
  ephemeral containers are out of the policy's stated `containers` /
  `initContainers` scope.
- B: A plus `pods/ephemeralcontainers` `UPDATE`, with resources required on
  every `ephemeralContainers` entry. Closes the debug side door, but
  `kubectl debug` and similar tools fail unless they set all four resources;
  adds a third CEL validation.
- C: `pods` `CREATE` only. Lowest blast radius for metadata/labels on existing
  Pods, but leaves `pods/resize` and update paths open (F3).

### Enablement (open question 2)

- **A (recommended):** policy row `enabled: "true"` in
  `argocd/config/features.yaml` for every cluster. Namespaces opt in only
  when labeled; an unlabeled cluster is unaffected. A label without the
  policy would fail open, so always-on avoids that drift.
- B: row disabled by default, enabled per profile/cluster or
  `argocd_app_enable_overrides`. Cost: a namespace can carry the opt-in label
  while the policy app is off, silently admitting non-compliant Pods.

### Phase 1 scope (open question 3)

- **A (recommended):** label the 8 live-compliant namespaces from the table
  above (per cluster, only where the namespace exists and its live Pods and
  templates are compliant). Gives incremental proof and immediately protects
  healthy workloads.
- B: wait until every non-compliant namespace is fixed, then label all
  namespaces at once. Larger blast radius, no incremental evidence, and delays
  any enforcement.

### `local-path-storage` (open question 4)

- **A (recommended):** add resources in its owning cluster-provisioning config
  outside this repo (it is not Helm/Argo-owned today), verify the Pod, then
  label it. Cost: a change outside this repo and a check that rebuilds and
  upgrades preserve it.
- B: permanent exception; never label `local-path-storage`. Cost: the
  storage provisioner stays unregulated and BestEffort, including during
  node pressure and CNPG PVC workflows.

## Decision

The owner fixed the mechanism and enforcement shape in the intake. This
section records the proposed implementation details with the owner's answers
to the four questions (2027-01-01). This ADR is **Proposed**; no implementation
starts before acceptance and a separate go.

1. **Mechanism.** Use one `ValidatingAdmissionPolicy` named
   `require-pod-resources` and one `ValidatingAdmissionPolicyBinding` named
   `require-pod-resources-enforce`.
2. **Policy.** `failurePolicy: Fail`. Match `apiGroups: [""]`,
   `apiVersions: ["v1"]`, `scope: Namespaced`, and the resource/operation set
   chosen in open question 1 (`A`: `pods` with `CREATE` and `UPDATE`, plus
   `pods/resize` with `UPDATE`). Validate every `containers` and
   `initContainers` entry for all four fields and requests <= limits. The
   chosen manifest (Q1 A) is:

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
       - name: initContainers
         expression: "has(object.spec.initContainers) ? object.spec.initContainers : []"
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
           variables.initContainers.all(c,
             has(c.resources)
             && has(c.resources.requests) && has(c.resources.limits)
             && 'cpu' in c.resources.requests && 'memory' in c.resources.requests
             && 'cpu' in c.resources.limits && 'memory' in c.resources.limits
             && !quantity(c.resources.requests['cpu']).isGreaterThan(quantity(c.resources.limits['cpu']))
             && !quantity(c.resources.requests['memory']).isGreaterThan(quantity(c.resources.limits['memory']))
           )
         message: "Every initContainer must set cpu and memory requests and limits, and requests must not exceed limits."
   ```

   The owner chose Q1 A; Q1 B and Q1 C remain recorded as rejected
   alternatives in Open questions. The CEL is deliberately guard-first;
   `status.typeChecking` must be clean before enabling any label (Test plan
   T1).

3. **Binding.** The binding carries `validationActions: [Deny]` and the
   namespace selector; the policy stays independent of namespace labels:

   ```yaml
   apiVersion: admissionregistration.k8s.io/v1
   kind: ValidatingAdmissionPolicyBinding
   metadata:
     name: require-pod-resources-enforce
   spec:
     policyName: require-pod-resources
     validationActions: ["Deny"]
     matchResources:
       namespaceSelector:
         matchLabels:
           resource-policy: enforce-resources
   ```

   The policy carries `failurePolicy: Fail`; the binding sets
   `validationActions: ["Deny"]` only (no `Warn`/`Audit` combination).

4. **GitOps delivery.** Add a directory app at
   `argocd/platform/pod-resource-policy/` with a `kustomization.yaml` and the
   two YAML manifests, plus a row `platform-pod-resource-policy` in
   `argocd/config/features.yaml`:

   - `sourceKind: directory`, `sourcePath: argocd/platform/pod-resource-policy`
   - `namespace: platform-system`, `createNamespace: "false"`
   - `autoSync: "true"`, `enabled: "true"` (Q2 A)
   - `wave: "-10"` (readability convention; the ApplicationSet has no
     Progressive Syncs, and the objects are cluster-scoped)
   - no `secretsPath`, `esoSecretsPath`, `pocketIdClient`, `homepage` or
     `waitForCrds` key.

   No Terraform `helm_release`, no local Helm chart, no `examples/` variable
   and no Terraform `kubernetes_manifest` for the policy objects. The
   Application owns only the cluster-scoped VAP and Binding; the Argo
   Application itself lives in `argocd` and targets `platform-system`.

5. **Namespace labels.** The label `resource-policy: enforce-resources` is
   added only in the owning config, never by ad hoc `kubectl label` (ADR-033):

   - Terraform-owned namespaces: add `labels` to the existing
     `kubernetes_namespace_v1` resource.
   - Helm-created `argocd` and `external-secrets`: add a
     `kubernetes_labels` resource with `depends_on = [helm_release.…]`, as
     `terraform/tailscale.tf` already does for PSA labels.
   - `tailscale-system`: extend the existing `kubernetes_labels.tailscale_system_psa`
     label map (or add a resource without dropping the three PSA labels).
   - `atuin`: add labels to the Namespace manifest in
     `argocd/bootstrap/namespaces.yaml`.
   - `cnpg-system`, `reloader`, `pocket-id-operator-system`: first move their
     Namespace objects into `argocd/bootstrap/namespaces.yaml` with
     `Prune=false,Delete=false`, and set `createNamespace: "false"` on those
     rows; then add labels there. Do not label a namespace until its
     resources are fixed.

6. **Rollout order (avoiding the BestEffort trap).**
   1. Sync the policy app with no namespace labels. Verify the VAP is
      accepted, `status.typeChecking` has no errors, and the binding matches
      no namespaces. Unlabeled namespaces admit both compliant and
      non-compliant Pods.
   2. For each target namespace, add resources to its workloads/operators and
      roll them out while the namespace is still unlabeled. Check all live
      Pods and templates, including init containers, CronJobs/Jobs and
      controller/operator-created Pods, are compliant.
   3. Only then add `resource-policy: enforce-resources` to that namespace in
      its owning config. Apply and verify the next rollout/replacement in that
      namespace.
   4. For phase 1, the owner chose `arc-systems`,
      `eso-sops-provider-system`, `pocket-id` and `argocd`; owner update
      (2027-01-01) adds the critical namespaces `cnpg-system`, `sops` and
      `external-secrets` as priority labels (per cluster where they exist and
      match the evidence; `arc-systems`, `eso-sops-provider-system` and
      `pocket-id` are already live-compliant). `argocd`, `cnpg-system`, `sops`
      and `external-secrets` are currently BestEffort, so fix their component
      resources and verify a healthy rollout before labeling them. The other
      five live-compliant namespaces (`atuin`, `coder`, `jellyfin`, `plex`,
      `vaultwarden`) remain unlabeled for now. For phase 2, follow the table
      above; do not label `postgresql`, `platform-apps`, `tailscale-system`,
      `cloudflare-operator-system`, `reloader`, `pocket-id-operator-system`,
      `homepage`, `t3-relay`, `arc-runners` or `cursor-agents` until the
      listed gap is fixed. Never label `kube-system`, `kube-public` or
      `kube-node-lease`. Leave empty namespaces unlabeled until they have
      workloads and passed the same check.

   Adding a label before fixing resources does not retroactively invalidate
   running Pods, but it blocks their replacements and controller rollouts; a
   BestEffort Pod that dies or is evicted cannot be recreated, and repairing
   its workload can be blocked because the new Pod is denied. That is why the
   order is resources first, label second.

7. **Rollback.**
   1. Immediate switch: remove `resource-policy: enforce-resources` from the
      namespace in Terraform or the Argo namespace manifest and apply. The
      binding selector stops matching that namespace; existing Pods are
      unaffected and non-compliant Pods can be created again.
   2. Per-namespace diagnosis: inspect the binding/policy status and the
      `ValidatingAdmissionPolicy` events/messages; no Pod restart is required
      to change enforcement.
   3. Full removal: remove all namespace labels first, then delete the
      Binding and then the Policy (either remove the two manifests from the
      synced directory and let auto-sync prune them, or `kubectl delete` the
      binding and policy explicitly). Removing the `platform-pod-resource-policy`
      row or deleting the generated Application is not enough: there is no
      resources finalizer and `preserveResourcesOnDeletion` is set, so
      cluster-scoped objects can remain orphaned. Verify no
      `ValidatingAdmissionPolicy`/binding named above remains and that a
      non-compliant Pod is admitted in a previously labeled namespace.
   4. No data migration or PVC change is involved, so rollback has no
      irreversible storage step.

8. **Repository and platform checks.** No files added to Pods; no database,
   OIDC, network path, Reloader annotation or published binary (see Context).

### Implementation touchpoints

- `argocd/platform/pod-resource-policy/` (kustomization, VAP, binding) and a
  `platform-pod-resource-policy` row in `argocd/config/features.yaml`.
- Labels in owning namespace resources (`terraform/` namespaces and
  `kubernetes_labels`, `argocd/bootstrap/namespaces.yaml`; move Argo-created
  namespaces and set `createNamespace: "false"` on the three rows).
- Delta resource fixes for phase 1 namespaces, if any drift appears, and
  phase 2 values in each app's owning files (CNPG cluster `cluster.resources`,
  CNPG operator values, Reloader values, pocket-id-operator values, homepage
  Deployment, t3-relay `rawResources.db`, platform-apps app values).
- A check script and workflow/CI test for the policy manifests (policy name,
  binding selector, `failurePolicy: Fail`, `Deny`, both `containers` and
  `initContainers`, all four fields, quantity comparison, no `pods/*`
  wildcard, no system namespace labels), in the style of existing checks.
- [ADR-019 shared-namespace checklist](../agents/shared-namespaces.md) and
  the [`adding-an-app`](../../.agents/skills/adding-an-app/SKILL.md)
  touchpoints are unaffected unless a new app row/namespace is touched;
  phase 2 changes follow `changing-app-secrets` only if secrets change (they
  should not).

## Consequences

- **Enforcement is opt-in and reversible per namespace.** A namespace without
  the label keeps current behavior; removing the label is immediate rollback.
  The tradeoff is that an unlabeled namespace can still run non-compliant
  Pods; labels must be maintained with the owning namespace config.
- **A label added too early can block recovery.** Existing non-compliant Pods
  keep running, but replacements, restarts, CronJob/Job Pods and operator
  reconciliations are denied. This is why the three already-compliant phase 1
  namespaces are labeled as-is, while `argocd`, `cnpg-system`, `sops` and
  `external-secrets` get resources before their labels, and other phase 2
  resources land first.
- **Controller-created Pods fail at Pod creation, not at the controller
  object.** Creating a Deployment or CronJob with a non-compliant template can
  succeed while its Pods fail; for CNPG the initdb Job and postgres Pod fail;
  for Tailscale the proxy StatefulSets fail; for cloudflare-operator the
  generated Deployment's Pods fail. Events appear on the controller/Job, not
  necessarily on the user-facing object.
- **System namespaces stay outside the policy.** `kube-system` includes Talos
  static control-plane Pods and system add-ons that cannot all be made
  compliant; `kube-public` and `kube-node-lease` are also excluded. This is an
  explicit boundary, not an oversight.
- **Two phase 2 namespaces are blocked on upstream resource controls.**
  Tailscale's generated `nameserver` Deployment has no DNSConfig resource
  field on the live CRD, and cloudflare-operator v0.14.0 hardcodes its
  cloudflared container. Labeling them now would break restarts or be
  reconciled back; they remain unlabeled until supported, or a separate
  decision replaces the component.
- **Failure policy is fail-closed.** A malformed CEL expression, type-check
  error or malformed quantity blocks matching Pod creation/updates. The
  policy must be tested and `status.typeChecking` inspected before labels are
  added.
- **`pods/resize` and `UPDATE` change the blast radius.** With Q1 A (owner
  answer), an in-place resize or metadata update on a non-compliant existing
  Pod is denied until it is compliant; Q1 C would leave resize as a bypass.
- **No new runtime component.** There is no controller, webhook or CRD to
  patch, monitor or scale; the API server evaluates the policy. The policy
  objects are cluster-scoped and outlive Application deletion unless removed
  deliberately.
- **Existing in-repo apps still have resource gaps.** `argocd`,
  `external-secrets`, `sops`, `cnpg-system` (phase 1) and the phase 2
  namespaces (including `platform-apps` and `tailscale-system`) remain
  non-compliant until their resources land; the phase 1 ones are fixed before
  their labels, and the rest stay unlabeled until fixed. This ADR does not
  silently fix them.

## Open questions for the owner

Owner answers recorded 2027-01-01:

1. **Which Pod mutations does the policy cover?**
   - A: `pods` `CREATE`+`UPDATE` plus `pods/resize` `UPDATE` — closes the
     in-place resize bypass; cost: metadata updates on existing non-compliant
     Pods are denied until compliant, and ephemeral containers remain out of
     scope.
   - B: A plus `pods/ephemeralcontainers` `UPDATE`, requiring resources on
     every `ephemeralContainers` entry — closes the debug side door; cost:
     `kubectl debug` and similar tools fail unless they set all four
     resources.
   - C: `pods` `CREATE` only — lowest blast radius for existing Pod metadata;
     cost: `pods/resize` and other update paths bypass the policy.
   - Something else: owner's answer.
   - Recommendation: **A** because prod runs Kubernetes 1.36 with in-place
     resize enabled (F3) and because the stated requirement is `containers`
     plus `initContainers`, not ephemeral containers.
   - **Owner answer (2027-01-01): A.**

2. **Is the policy Application always on, with namespaces opting in by
   label?**
   - A: row `enabled: "true"` in `features.yaml` for every cluster; labels
     opt in namespaces. Cost: the policy object exists even in clusters with
     no labels, and a label added before resources will block Pods.
   - B: row disabled by default, enabled per profile or cluster override.
     Cost: a label can exist while the policy is off, silently failing open.
   - Something else: owner's answer.
   - Recommendation: **A** because the label is the switch and an always-on
     reusable policy prevents the fail-open state.
   - **Owner answer (2027-01-01): A.**

3. **What is the phase 1 rollout scope?**
   - A: label the 8 live-compliant namespaces now
     (`arc-systems`, `atuin`, `coder`, `eso-sops-provider-system`,
     `jellyfin`, `plex`, `pocket-id`, `vaultwarden`), per cluster only where
     they exist and remain compliant. Cost: requires phase 2 work separately
     and per-cluster verification.
   - B: wait until all non-compliant namespaces are fixed, then label every
     namespace once. Cost: larger change set, no incremental proof, delayed
     enforcement.
   - Something else: owner's answer.
   - Recommendation: **A** because the compliance evidence already exists
     for these namespaces and the label is reversible.
   - **Owner answer (2027-01-01): custom phase 1 scope — `arc-systems`,
     `eso-sops-provider-system`, `pocket-id`, `argocd`.** Owner update
     (2027-01-01): the critical namespaces `cnpg-system`, `sops` and
     `external-secrets` join phase 1 as priority labels. For `argocd`,
     `cnpg-system`, `sops` and `external-secrets`, fix component resources and
     verify rollout before the label (owner confirmed resources-first); the
     other five live-compliant namespaces (`atuin`, `coder`, `jellyfin`,
     `plex`, `vaultwarden`) stay unlabeled for now.

4. **How should `local-path-storage` be handled?**
   - A: add resources in its owning cluster-provisioning config outside this
     repo, verify, then label it. Cost: work outside this repo and proof that
     rebuild/upgrade keeps the change.
   - B: permanent exemption; never label `local-path-storage`. Cost: the
     storage provisioner stays BestEffort and unregulated under node
     pressure.
   - Something else: owner's answer.
   - Recommendation: **A** because it is critical for CNPG PVCs; if the
     provisioning config cannot own it, B must be recorded as an explicit
     exception in the namespace list.
   - **Owner answer (2027-01-01): A.**

## Test plan

Prove on the reused k3d sandbox with
[`testing-app-changes`](../../.agents/skills/testing-app-changes/SKILL.md),
then on prod only after the owner accepts this ADR, implements it, and gives a
separate go.

- **T1. Apply and type-check.** Apply the VAP and binding on k3d (k3s
  `v1.32.5`): both are accepted, `kubectl get validatingadmissionpolicy
  require-pod-resources -o yaml` shows no `status.typeChecking` errors, the
  binding references the policy, and `failurePolicy` is `Fail`,
  `validationActions` is `[Deny]`. The policy has non-empty resource rules
  and operations (F2). Confirm no CRD or webhook Service was created.
- **T2. CEL matrix.** With a labeled test namespace, create a Pod with one
  container. Deny when any one of `requests.cpu`, `requests.memory`,
  `limits.cpu`, `limits.memory` is missing, or `resources` is missing, or
  request > limit (cpu and memory separately). Allow a fully compliant Pod,
  a Pod with no `initContainers`, and a Pod whose initContainer and both
  containers are compliant. Test multiple containers where only one is bad,
  an initContainer missing each field, and equivalent quantities
  (`500m` <= `0.5`, `1Gi` <= `1024Mi`, request `1001m` > limit `1`). Test a
  valid quantity in scientific/decimal notation if supported and record any
  CEL error; any evaluation error must fail closed and be fixed before
  rollout.
- **T3. Mutation and bypass matrix.** Test the Q1 choice: if A, an in-place
  `pods/resize` to non-compliant resources is denied and a compliant resize
  succeeds; updating metadata on an existing non-compliant Pod is denied
  until replaced; deleting that Pod is allowed; `kubectl debug` behavior is
  recorded. If B, `pods/ephemeralcontainers` without resources is denied; if
  C, record that resize/update succeeds and document the accepted bypass.
- **T4. Label kill switch.** In a labeled namespace, a non-compliant Pod is
  denied. Remove the label with the owning config (or `kubectl label
  namespace … resource-policy-` on the sandbox only); the same Pod is
  admitted. Re-add it; it is denied again. Existing Pods stay untouched
  throughout.
- **T5. Controller-created Pods.** In a labeled sandbox namespace, a
  Deployment with a non-compliant template leaves Pod creation denied and an
  event on the ReplicaSet; fixing the template and rolling out succeeds. A
  CronJob/Job with a missing initContainer field produces a failed Pod
  creation until fixed; after fix, the Job completes. For CNPG, verify the
  initdb Job and postgres Pod with `cluster.resources` set; for Tailscale
  ProxyClass verify the proxy StatefulSet containers; record that the
  nameserver/cloudflared blockers cannot be labeled.
- **T6. Namespace ownership and labels.** `terraform plan` for adding the
  label shows an in-place label update without namespace replacement; the
  `tailscale-system` PSA labels are preserved. `argocd/bootstrap/namespaces.yaml`
  applies the moved Namespace objects and leaves them on root app deletion
  (`Prune=false,Delete=false`). `kubectl get ns -l
  resource-policy=enforce-resources` matches only the intended phase 1
  namespaces, and no system namespace matches.
- **T7. Argo lifecycle.** On k3d, enable the policy row, sync, and verify the
  Application is `Synced`/`Healthy` and the VAP/Binding exist. Remove the row
  or disable it: record that the VAP/Binding remain (no resources finalizer,
  `preserveResourcesOnDeletion`). Re-enable or prune from source; document
  the manual `kubectl delete` order (binding then policy) as the full
  rollback.
- **T8. Prod phase 1 gate (after separate go).** Confirm policy and binding
  exist with no labels; fix `argocd`, `cnpg-system`, `sops` and
  `external-secrets` component resources and verify their rollouts, then add
  labels only to the phase 1 namespaces (`arc-systems`,
  `eso-sops-provider-system`, `pocket-id`, `argocd`, `cnpg-system`, `sops`,
  `external-secrets`) in their owning configs; verify a sample deployment
  restart/replacement in each succeeds and all Pods remain Ready. Confirm all other namespaces (including the other five
  live-compliant namespaces and phase 2) remain unlabeled and their existing
  non-compliant Pods are untouched. Record the before/after namespace label
  list and Pod counts.
- **T9. Prod rollback gate.** Remove one phase 1 namespace label and verify
  its next Pod create is admitted even if non-compliant; re-add if keeping
  policy. Full removal test: remove labels, delete binding then policy,
  confirm no VAP/Binding remains and admission behaves as before. No data or
  PVC state is involved.

## Amendment (2027-01-01): implementation findings

**A1 (T2).** A missing request is copied from the limit before admission, so
such a Pod is admitted. Missing limits and missing `resources` are denied. A
request above its limit gets the built-in error.

**A2 (baseline table, decision 6).** `arc-systems` also hosts the ARC listener,
absent during the inventory. It gets resources before the label.

**A3 (T3).** k3s `v1.32.5` has no `pods/resize`. That test needs Kubernetes
1.33 or newer.

**A4 (decision 7).** Never downgrade straight past this release. Return to
`RESOURCES_SHA` first, so the `cnpg-system` label is gone before the operator
loses its resources.
