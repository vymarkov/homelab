# ADR-060 Pod resource admission rollout

## Scope

This upgrade adds one shared Kubernetes ValidatingAdmissionPolicy for
application containers and native sidecars. Every service opts in through a
separate binding. The initial revision installs the policy with zero
bindings. Pocket ID is the first opt-in. The
[ADR coverage table](../decisions/ADR-060-pod-resource-admission-policy.md#decision)
records the phase 1 targets and the later workload gates.

The starting point is the deployment's currently pinned, healthy revision
without this policy. The policy shipped in v0.13.0. Kubernetes 1.30 or newer
serves the stable admission API. The resize test needs a sandbox that
serves `pods/resize`. The rollout changes no database or PVC state.

## Status

| Service | Switch | On in prod since |
|---|---|---|
| Pocket ID | `rawResources.resource-policy.enabled` in `argocd/apps/pocket-id/values.yaml` | 2027-01-02 |
| PostgreSQL (`postgresql` cluster) | `resourcePolicy.enabled` in `argocd/platform/cnpg-cluster/values.yaml` | 2027-01-02 |
| Argo CD, External Secrets, eso-sops-provider | `pod_resource_policy_bindings` in the deployment's Terraform root | 2027-01-02 |

`scripts/check-pod-resource-policy.sh` lists the Git-enabled services in
`enabled_in_git`; every other switch must stay false.

## Prerequisites

- Use the deployment's Terraform root and its verified Kubernetes context.
  For the reused k3d sandbox the root is the state checkout's
  `examples/complete/`. Confirm the cluster identity before running commands.
- Confirm the API serves both policy kinds. Verify Argo CD can apply them
  through the default AppProject and confirm that cluster-admin access
  works independently of Argo CD.
- Pin production's `argocd_code_revision` to its current approved commit
  before implementation merges. Check any separate values overlay revision
  that supplies app values. Advance production only after the owner gives a
  separate rollout go.
- The six wrapper rows (`chartPath` in `argocd/config/features.yaml`) read
  upstream values one level down, under the dependency key. Before the
  revision bump, add the nested copy to every consumer overlay for those
  rows, and keep the old top-level keys until the bump is live. An overlay
  read from a moving branch serves both revisions during the switch. For
  example, `platform-cnpg-cluster-helm` needs `cluster.backups` and
  `cluster.cluster.env`; a top-level `backups` alone silently turns CNPG
  backups off.
- The Terraform resource files in `terraform/helm-values/` take effect on
  the next apply, whatever the binding switches say. Compare their limits
  with the live working set before the bump.

## Upgrade

1. In k3d, set the implementation revision using the
   [sandbox procedure](../../.agents/skills/testing-app-changes/SKILL.md).
   Run `terraform plan -input=false -out=/tmp/adr060.plan` from the deployment
   root. Review the revision and Helm resource updates. Stop on unexpected
   Namespace, Ingress, Tailscale proxy or hostname changes. Apply the saved
   plan when it contains the expected changes.
2. Sync `platform-pod-resource-policy` on the policy-only revision. Check
   `kubectl get validatingadmissionpolicy require-pod-resources -o yaml`
   after type checking completes. Confirm there are no expression warnings.
   Check that `kubectl get validatingadmissionpolicybindings -o yaml`
   contains no binding referencing this policy. Production advances to this
   revision first after its separate go.
3. Verify the actual Pocket ID Pod labels and resources. In a later
   revision, set `rawResources.resource-policy.enabled: true` in
   `argocd/apps/pocket-id/values.yaml`. Sync and verify the app-owned
   `require-pod-resources-pocket-id` binding, Pocket ID readiness and Pod
   admission. Set it back to `false` to roll back its binding.
4. Opt in each remaining service after its covered containers have
   resources and replacements have passed verification. For a workload
   Terraform installs, add its name to `pod_resource_policy_bindings` in the
   deployment's root module and apply (`argocd`, `external-secrets`,
   `sops-secrets-operator`, `eso-sops-provider`, `tailscale-operator`,
   `tailscale-proxy`, `tailscale-nameserver`, `cursor-agent`); remove it to
   roll back. For Argo-delivered bindings, use the switch in the
   service's own home as in step 3: its `values.yaml` flag
   (`resourcePolicy.enabled` for Forgejo, Coder, Verdaccio,
   `cloudflare-public-edge` and the wrapper charts of the ARC controller,
   CNPG operator, PostgreSQL, Reloader and Pocket ID operator;
   `resourcePolicy.runners.enabled` and `resourcePolicy.listener.enabled`
   for the ARC scale set; `rawResources.resource-policy-db.enabled` for
   the T3 Relay database), the commented line in the Homepage or Cloudflare
   operator `kustomization.yaml`, or `resourcePolicy` in the Hermes roster
   file. Apply and verify
   platform workloads' resources first, including the Argo CD Redis hook,
   the CNPG operator, and the ARC listener when present.
5. Verify later services individually using the ADR table. For Cursor,
   check the environment-specific StatefulSet label. For the local-path
   provisioner, fix resources in its owning repository and verify the
   namespace. For Tailscale proxies, configure the target ProxyClass Pod
   label `homelab/resource-policy: tailscale-proxy` and resources before
   activating the proxy binding. The Tailscale DNS nameserver and
   `homelab-public` cloudflared have staged selectors and remain out of
   enforcement until their operators support the required resources.

## Verification

- Check that Argo CD shows both the owner and the workload Synced/Healthy.
  Compare live Pod labels, including labels on hook, backup and initdb
  Jobs, against the binding's namespace and object selectors.
- In k3d, use server-side dry runs to verify a matching Pod with valid
  containers and a resource-less ordinary init container is admitted.
  Confirm a missing application or sidecar CPU or memory limit is denied.
  Test a neighbor in the same namespace, a same-labeled Pod in another
  namespace and removal of the target binding. Check that a second active
  binding still enforces its own scope.
- On the reused k3d v1.32.5 sandbox, an isolated admission test passed those
  cases, request defaulting and the update check for removing a target Pod
  label. The API server also accepted all 24 then-platform bindings
  in a server-side dry run. The sandbox was following `feat/eso-sops-steady-state`; its root
  revision and deployed applications were left alone. Temporary policies,
  bindings and namespaces were cleaned up. The full Argo branch rollout and
  a live `pods/resize` check still require their respective sandbox runs.

## Recovery

1. Turn the service's switch back off (flag to `false`, comment out its
   `kustomization.yaml` line, or drop its name from
   `pod_resource_policy_bindings` and apply), and sync with prune. Verify the binding is gone, another binding does not still match
   the service, and admission behaves as expected.
2. If the affected Argo CD components cannot sync, remove the binding from
   Git and use independent cluster-admin access to explicitly delete that
   binding on the affected cluster. Point reconciliation at the corrected
   revision before resuming it. Do the same for an orphaned binding.
3. If converting an installation of the old implementation, confirm the
   intended service bindings before pruning
   `require-pod-resources-enforce`. Remove the old namespace labels through
   their existing owners after that binding is gone. If a Namespace
   manifest is protected from pruning, clean its label before retiring its
   Git ownership. Verify no old broad binding still matches.
4. For full removal, remove and verify every binding first. Remove the
   policy from Git, disable reconciliation for the empty policy Application
   and explicitly delete the VAP. Verify the admission objects stay gone
   and running Pods remain healthy.
