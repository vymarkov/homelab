# Shared platform namespaces — design

- **Date:** 2026-10-24
- **Status:** Proposed
- **Repo / base:** `vymarkov/k8s-homelab`: phase 1 on `master` (`d795a41`), then Backstage on `archy/adr-018-backstage` after merging `master`
- **Related:** ADR-019, ADR-018, PR #47, PR #42

## 1. Goal

New apps go into one of two shared namespaces that Terraform owns:
`platform-apps` and `platform-system` (rule in ADR-019 §1). Backstage is the first app.

## 2. Current state

| Item | Now |
|------|-----|
| Namespaces | one per app. Terraform owns eight on `master`: `postgresql`, `sops`, `argocd` (`kubernetes_namespace_v1.argocd_backup`, `local.argocd_backup_namespace`), `cursor-agents` (`var.cursor_self_hosted_agents_config.namespace`, default), `pocket-id`, `homepage`, `coder`, `coder-workspaces`. Argo creates the rest |
| Operators | each in its own namespace: `argocd`, `sops`, `tailscale-system` (Terraform `helm_release`; SOPS can also be Argo `platform-sops-secrets-operator`), `cnpg-system` (Argo `platform-cnpg-operator`) |
| Backstage (#47) | `kubernetes_namespace_v1.backstage` with `count = var.backstage_enabled`, namespace `backstage` |
| Backstage resources | `backstage-public` (ConfigMap), `backstage-oidc`, `backstage-env` (Secrets), Service + Ingress `backstage`. All already prefixed |
| Backstage ServiceAccount | not set in `values.yaml`, so the pod uses the chart default |
| CNI on prod | flannel only, so NetworkPolicy is not enforced |

## 3. Files

| File | Change |
|------|--------|
| `terraform/namespaces.tf` | new: two namespaces (names in locals), no count, no flag, `depends_on` the Terraform operator releases in other namespaces |
| `terraform/network-policies.tf` | new: policies behind `var.network_policies_enabled` |
| `terraform/variables.tf` | `network_policies_enabled` (bool, default `false`) |
| `examples/complete/main.tf`, `variables.tf` | pass `network_policies_enabled` through (default `false`), for check 9 |
| `terraform/backstage.tf` | drop the namespace resource and `backstage_namespace`, use `platform_apps` |
| `terraform/pocketid-oidc.tf` | `backstage_oidc` namespace becomes `platform_apps` |
| `argocd/config/features.yaml` | `app-backstage-secrets`, `app-backstage`: `namespace: platform-apps` |
| `argocd/apps/backstage/values.yaml` | ServiceAccount block; `kubectl -n backstage` in comments becomes `-n platform-apps` |
| `argocd/apps/backstage/secrets/sopssecret-backstage.enc.yaml` | `metadata.namespace: platform-apps`, set by the owner with `sops set` (the MAC covers the whole file) |
| `AGENTS.md` | shared-namespace rules, the review checklist (§4.3) and the Don'ts exception |
| `docs/decisions/ADR-018-backstage.md`, its spec, `docs/oidc-pocket-id.md` | Backstage namespace is `platform-apps` |

## 4. Design

### 4.1 Namespaces

```hcl
# ADR-019: shared namespaces. Always on. Never add count or for_each here,
# so no per-app flag can delete them. Only a full destroy removes them.
locals {
  platform_apps_namespace   = "platform-apps"
  platform_system_namespace = "platform-system"
}

resource "kubernetes_namespace_v1" "platform_apps" {
  metadata { name = local.platform_apps_namespace }
  # Destroy order: namespaces (and the CRs in them) go before the operators,
  # which run in their own namespaces (ADR-019 §1), never in these.
  depends_on = [helm_release.argocd, helm_release.sops_secrets_operator, helm_release.tailscale_operator]
}
# platform_system: same shape.
```

App resources use `namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name`.
The reference also orders the apply: namespace first, then the Secret, ConfigMap and Ingress.
On destroy, Terraform deletes dependents first. So the namespaces are emptied
while Argo CD, the SOPS operator (owns the SopsSecrets) and the Tailscale
operator (puts a finalizer on its Ingresses) still run. Argo-managed operators
(CNPG in `cnpg-system`) are covered by `helm_release.argocd`. Operators with
finalizer CRs never run in a shared namespace (ADR-019 §1): installed there,
their release would reference `platform_system` while `platform_system`
`depends_on` it (a cycle), and they would be deleted together with their CRs.
A new Terraform-managed operator lives in `<operator>-system` and is added to
`depends_on` when its CRs live here.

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
- `features.yaml`: both Backstage entries `namespace: platform-apps`,
  `createNamespace: "false"`.
- `network-policies.tf`: `backstage-allow-ingress` (§4.5).
- No state migration. `backstage_enabled` is `false` on prod, so the
  `backstage` namespace was never applied there. A k3d sandbox that has it is
  rebuilt (`just destroy` + `just provision`).

### 4.3 Review checklist (no guard)

No script or CI step enforces ADR-019 §1-§3 or §4.1 above; review
does, with the checklist in AGENTS.md (Namespace creation). An offline guard
script was dropped on 2026-10-24 as too much code for the current number of
apps (ADR-019, Alternatives).

### 4.4 RBAC

No Role or RoleBinding in a shared namespace may grant `get`/`list`/`watch` on
`secrets`. The Backstage chart creates no Role, and check 4 below proves the result.
This only limits API reads. Mounts are not RBAC-controlled (ADR-019 Risks),
so review (§4.3) is the only check on them.

### 4.5 NetworkPolicy (off)

All resources in `terraform/network-policies.tf` have
`count = var.network_policies_enabled ? 1 : 0`:
- `default-deny-ingress` in each shared namespace (empty `podSelector`, `policyTypes = ["Ingress"]`);
- `backstage-allow-ingress`: TCP 7007 to the Backstage pods, only from namespace
  `tailscale-system` (Tailscale proxies). It also needs `var.backstage_enabled`.

Egress stays open. Backstage reaches Pocket ID through the tailnet and also
talks to GitHub, so egress rules belong in the CNI ADR. Before the flag is
turned on, that ADR adds allows for `platform-system` consumers in other
namespaces and for Homepage `siteMonitor` probes to in-cluster URLs.

## 5. Rollout

1. Phase 1 merges on `master` after k3d checks 1, 2, 7, 8, 6 pass. Prod
   apply creates the two empty namespaces and changes nothing else.
2. #47 merges `master`, then moves Backstage: drops
   `kubernetes_namespace_v1.backstage` and the `backstage_namespace` local,
   adds the ServiceAccount and the allow policy, the owner sets the SopsSecret
   namespace with `sops set`, and ADR-018, its spec and `docs/oidc-pocket-id.md`
   say `platform-apps`. Then k3d checks 1, 7, 8, 3, 4, 6 run.
3. A later app follows the rule. It adds no namespace code.

## 6. Verification (k3d)

Run on `homelab-sandbox`, on workers `homelab-cursor-agent-prod-0/1/2` only.

Each PR has a `TEST-PLAN.sh` that runs these checks and prints PASS/FAIL. It
aborts unless the kube context is `k3d-homelab-sandbox` on a local API
endpoint. Phase 1 runs 1, 2, 7, 8, (9), 6; #47 runs 1, 2, 7, 8, 3, 4, (9), 6.

| # | Check | Pass |
|---|-------|------|
| 1 | Fresh cluster, `just provision`, then `plan -detailed-exitcode` | both namespaces Active; plan shows 0 changes |
| 2 | Per-app flag off, `terraform plan` in `examples/complete`. Phase 1: `-var coder_enabled=false` (no app lives in a shared namespace on `master` yet, so this only shows that a flag never reaches the namespaces). #47: `-var backstage_enabled=false`, which #47 passes through `examples/complete` (the real risk: an app *inside* `platform-apps`) | phase 1: changes, none to `kubernetes_namespace_v1.platform_apps` / `platform_system`. #47: Backstage's Terraform objects (ConfigMap `backstage-public`, Tailscale Ingress) are deleted, the namespaces are not |
| 3 | Argo syncs `app-backstage*` | both Applications Synced/Healthy; deploy Available in `platform-apps`; Pocket ID login works (manual) |
| 4 | `kubectl -n platform-apps get deploy backstage -o jsonpath='{.spec.template.spec.serviceAccountName}'`, `kubectl -n platform-apps get sa backstage`, then `kubectl auth can-i get\|list\|watch secrets --as=system:serviceaccount:platform-apps:backstage -n platform-apps` | `backstage`; SA exists with `automountServiceAccountToken: false`; `no` ×3 |
| 5 | Removed: the offline guard was dropped on 2026-10-24 (ADR-019, Alternatives) | — |
| 7 | Argo does not own the namespaces | both in Terraform state; no `argocd.argoproj.io/*` or `app.kubernetes.io/instance` label/annotation on them; every Application targeting them has `CreateNamespace=false` |
| 8 | `platform-system` after apply | only `serviceaccount/default` and `configmap/kube-root-ca.crt` |
| 9 | Optional, **k3d only, not prod evidence**: apply with `-var network_policies_enabled=true`, curl from pods | phase 1: a test pod in `platform-apps` is reachable before, blocked after. #47: Backstage 7007 refused from `default`, served from `tailscale-system`. Flag back off afterwards |
| 6 | `just destroy` (recipe in `examples/complete/justfile`), unchanged, **after** check 3 with Backstage synced | exits 0 within 30 min; both namespaces deleted with the rest; no manual finalizer removal; cluster gone |

Check 4 reads the Deployment's ServiceAccount first, because `can-i` also says
`no` for a ServiceAccount that does not exist. Check 3 is blocked until the
`GITHUB_TOKEN` placeholder in the Backstage SopsSecret holds a real PAT
(`just backstage-check` refuses an enabled app with the placeholder).

## 7. Out of scope

See ADR-019, Implementation notes.
