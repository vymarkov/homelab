# Shared platform namespaces — design

- **Date:** 2026-10-24
- **Status:** Proposed
- **Repo / base:** `vymarkov/k8s-homelab`, `master` (+ `archy/adr-018-backstage` for Backstage)
- **Related:** ADR-019, ADR-018, PR #47, PR #42

## 1. Goal

New apps go into one of two shared namespaces that Terraform owns:
`platform-apps` and `platform-system` (rule in ADR-019 §1). Backstage is the first app.

## 2. Current state

| Item | Now |
|------|-----|
| Namespaces | one per app. Terraform owns `coder` and `homepage`, Argo creates the rest |
| Backstage (#47) | `kubernetes_namespace_v1.backstage` with `count = var.backstage_enabled`, namespace `backstage` |
| Backstage resources | `backstage-public` (ConfigMap), `backstage-oidc`, `backstage-env` (Secrets), Service + Ingress `backstage`. All already prefixed |
| Backstage ServiceAccount | not set in `values.yaml`, so the pod uses the chart default |
| CNI on prod | flannel only, so NetworkPolicy is not enforced |

## 3. Files

| File | Change |
|------|--------|
| `terraform/namespaces.tf` | new: two namespaces, no count, `prevent_destroy` |
| `terraform/network-policies.tf` | new: policies behind `var.network_policies_enabled` |
| `terraform/variables.tf` | `network_policies_enabled` (bool, default `false`) |
| `terraform/backstage.tf` | drop the namespace resource and `backstage_namespace`, use `platform_apps` |
| `terraform/pocketid-oidc.tf` | `backstage_oidc` namespace becomes `platform_apps` |
| `argocd/config/features.yaml` | `app-backstage-secrets`, `app-backstage`: `namespace: platform-apps` |
| `argocd/apps/backstage/values.yaml` | ServiceAccount block; `kubectl -n backstage` in comments becomes `-n platform-apps` |
| `scripts/check-platform-namespaces.sh` | new guard |
| `.github/workflows/homepage-checks.yaml` | run the guard; add it, `terraform/**` and `argocd/config/features.yaml` to `paths` |
| `examples/complete/justfile`, `.github/workflows/dr-test.yaml` | `state rm` the namespaces before destroy |
| `AGENTS.md`, `docs/decisions/ADR-018-backstage.md` | namespace exception; Backstage namespace |

## 4. Design

### 4.1 Namespaces

```hcl
# ADR-019: shared namespaces. Always on. Never add count or for_each here.
resource "kubernetes_namespace_v1" "platform_apps" {
  metadata { name = "platform-apps" }
  lifecycle { prevent_destroy = true }
}

resource "kubernetes_namespace_v1" "platform_system" {
  metadata { name = "platform-system" }
  lifecycle { prevent_destroy = true }
}
```

App resources use `namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name`.
The reference also orders the apply: namespace first, then the Secret, ConfigMap and Ingress.

### 4.2 Backstage

- `backstage_public`, `backstage_tailscale` and `backstage_oidc` point at `platform_apps`.
  Their names do not change.
- `values.yaml`:
  ```yaml
  serviceAccount:
    create: true
    name: backstage
    automountServiceAccountToken: false   # Backstage does not call the k8s API
  ```
- No state migration. `backstage_enabled` is `false` on prod, so the
  `backstage` namespace was never applied there. A k3d sandbox that has it is
  rebuilt (`just destroy` + `just provision`).

### 4.3 Name guard: `scripts/check-platform-namespaces.sh`

It works offline from Git (yq, grep) and prints `ok`. It fails when any of these is true:
1. `kubernetes_namespace_v1` for either namespace is outside `terraform/namespaces.tf`,
   or that file has `count`/`for_each`, or it has fewer than two `prevent_destroy = true`.
2. A `features.yaml` entry with namespace `platform-apps` or `platform-system`
   lacks `createNamespace: "false"`.
3. An entry's resource name is not `<app>` or `<app>-*`. The app key is the
   entry name minus `app-`/`platform-` and minus `-secrets`
   (`app-backstage-secrets` → `backstage`). The names checked are:
   - `fullnameOverride` and `serviceAccount.name` in the Helm values;
   - `metadata.name` and SopsSecret `secretTemplates[].name` under a
     directory entry's path;
   - `metadata { name }` of Terraform resources in a shared namespace. These
     must match the key of some entry in that namespace (the file name does
     not count: `backstage-oidc` lives in `pocketid-oidc.tf`).
4. The same name is used twice in one namespace by different app keys, or by
   two Terraform resources.

### 4.4 RBAC

No Role or RoleBinding in a shared namespace may grant `get`/`list`/`watch` on
`secrets`. The Backstage chart creates no Role, and check 4 below proves the result.

### 4.5 NetworkPolicy (off)

All resources in `terraform/network-policies.tf` have
`count = var.network_policies_enabled ? 1 : 0`:
- `default-deny-ingress` in each shared namespace (empty `podSelector`, `policyTypes = ["Ingress"]`);
- `backstage-allow-ingress`: TCP 7007 to the Backstage pods, only from namespace
  `tailscale-system` (Tailscale proxies). It also needs `var.backstage_enabled`.

Egress stays open. Backstage reaches Pocket ID through the tailnet and also
talks to GitHub, so egress rules belong in the CNI ADR.

### 4.6 Destroy paths

`prevent_destroy` fails the whole destroy plan. Before destroy:
```sh
terraform state rm 'module.k8s.kubernetes_namespace_v1.platform_apps' \
                   'module.k8s.kubernetes_namespace_v1.platform_system'
```
This goes in `just destroy` (before `apply -destroy`) and in the dr-test.yaml
"Terraform destroy" step. The namespaces then go away with the cluster.

## 5. Rollout

1. Phase 1 merges (alone or inside #47). Prod apply creates the two empty
   namespaces and changes nothing else.
2. #47 moves Backstage, then runs the k3d checks below.
3. A later app follows the rule. It adds no namespace code.

## 6. Verification (k3d)

Run on `homelab-sandbox`, on workers `homelab-cursor-agent-prod-0/1/2` only.

| # | Check | Pass |
|---|-------|------|
| 1 | Fresh cluster, first `terraform apply`, then `plan` | both namespaces exist; plan shows 0 changes |
| 2 | `terraform plan -var backstage_enabled=false` | no change to `kubernetes_namespace_v1.platform_apps` |
| 3 | Argo syncs `app-backstage*` | pod Ready in `platform-apps`; Pocket ID login works |
| 4 | `kubectl -n platform-apps get deploy backstage -o jsonpath='{.spec.template.spec.serviceAccountName}'`, then `kubectl auth can-i get secrets --as=system:serviceaccount:platform-apps:backstage -n platform-apps` | `backstage`, then `no` |
| 5 | Copy an entry under a second app key with the same resource name, run the guard | guard fails; after reverting, prints `ok` |

Check 4 reads the Deployment's ServiceAccount first, because `can-i` also says
`no` for a ServiceAccount that does not exist.

## 7. Out of scope

See ADR-019, Implementation notes.
