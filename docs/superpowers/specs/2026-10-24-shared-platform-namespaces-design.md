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
| CI | GitHub Actions runs no jobs on this account; local `just` recipes are the real gate |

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
| `argocd/apps/backstage/secrets/sopssecret-backstage.enc.yaml` | `metadata.namespace: platform-apps`, set by Vitaly with `sops set` (the MAC covers the whole file) |
| `scripts/check-platform-namespaces.sh`, `scripts/check-platform-namespaces-test.sh` | new guard and its negative self-test |
| `justfile` | `just platform-namespaces-check`: self-test, then guard |
| `.github/workflows/homepage-checks.yaml` | run both scripts; add `scripts/check-platform-namespaces*` to `paths` (`terraform/**` and `argocd/config/features.yaml` are already there) |
| `AGENTS.md` | shared-namespace rules and the Don'ts exception |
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

### 4.3 Name guard: `scripts/check-platform-namespaces.sh`

It works offline from Git (yq, grep, awk) and prints `ok`. It reads only:
- `argocd/config/features.yaml`: entries whose `namespace` is a shared one,
  fields `name`, `namespace`, `createNamespace`, `sourceKind`, `chart`,
  `sourcePath`, `valuesPath`, `valueFile`;
- Helm entries: `<valuesPath>/<valueFile>` (no chart render, no other values);
- other entries: every `*.yaml` / `*.yml` under `sourcePath`, recursively,
  `*.enc.yaml` included (SOPS leaves `metadata` and `secretTemplates[].name`
  in clear);
- `terraform/namespaces.tf`; `terraform/**/*.tf` for literal names; top-level
  `terraform/*.tf` for resources whose `metadata.namespace` is
  `kubernetes_namespace_v1.platform_*.metadata[0].name` or
  `local.platform_*_namespace` (the second fails rule 1).
References are found by a recursive walk of every map in the file, so nested
values such as `backstage.extraEnvVarsSecrets` and `backstage.extraAppConfig`
count.

Run it as `just platform-namespaces-check`, which first runs
`scripts/check-platform-namespaces-test.sh` (fixture, one negative case per
rule). It fails when any of these is true:
1. `kubernetes_namespace_v1` for either namespace is outside `terraform/namespaces.tf`,
   or that file has `count`/`for_each`, or a literal name is used elsewhere, or
   a Terraform object uses `local.platform_*_namespace` instead of the resource
   (the local carries no dependency, so create and destroy order break).
2. A `features.yaml` entry with namespace `platform-apps` or `platform-system`
   lacks `createNamespace: "false"`, a Helm entry lacks `serviceAccount.name`,
   or a directory manifest pins another `metadata.namespace`.
3. An entry's resource name is not `<app>` or `<app>-*`. The app key is the
   entry name minus `app-`/`platform-` and minus `-secrets`
   (`app-backstage-secrets` → `backstage`). The names checked are:
   - `fullnameOverride` and `serviceAccount.name` in the Helm values;
   - `metadata.name` and SopsSecret `secretTemplates[].name` under a
     directory entry's path;
   - `metadata { name }` of Terraform resources in a shared namespace. These
     must match the key of some entry in that namespace (the file name does
     not count: `backstage-oidc` lives in `pocketid-oidc.tf`).
4. A Secret or ConfigMap that the entry references is not `<app>` or
   `<app>-*` (`kube-root-ca.crt` is allowed): `secretKeyRef`, `configMapKeyRef`,
   `envFrom[].secretRef` / `configMapRef`, `volumes[].secret.secretName`,
   `volumes[].configMap`, `imagePullSecrets`, `serviceAccountName`, chart
   `extraEnvVarsSecrets` / `extraEnvVarsCM` / `extraAppConfig[].configMapRef`,
   `existingSecret` / `existingConfigMap`.
5. The same name is used twice in one namespace by different app keys, or by
   two Terraform resources of the same type. One app key that is a prefix of
   another (`foo` and `foo-bar`) also fails, because names would be ambiguous.
6. A shared entry looks like an operator: a directory manifest of kind
   `CustomResourceDefinition`, or `operator` in the entry name or `chart`.
   This is a heuristic; review applies ADR-019 §1 (for example, the chart
   `cloudnative-pg` is an operator without the word).

The guard sees Git, not the cluster: it does not render charts, parse
`kubernetes_manifest` or read chart defaults. The `default-deny-ingress`
policies belong to no app and are exempt from rule 3.

### 4.4 RBAC

No Role or RoleBinding in a shared namespace may grant `get`/`list`/`watch` on
`secrets`. The Backstage chart creates no Role, and check 4 below proves the result.
This only limits API reads. Mounts are not RBAC-controlled (ADR-019 Risks),
so rule 4 of the guard is the only check on them.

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

1. Phase 1 merges on `master` after `just platform-namespaces-check` prints
   `ok` and k3d checks 1, 2, 5, 7, 8, 6 pass. Prod apply creates the two empty
   namespaces and changes nothing else.
2. #47 merges `master`, then moves Backstage: drops
   `kubernetes_namespace_v1.backstage` and the `backstage_namespace` local,
   adds the ServiceAccount and the allow policy, Vitaly sets the SopsSecret
   namespace with `sops set`, and ADR-018, its spec and `docs/oidc-pocket-id.md`
   say `platform-apps`. Then k3d checks 1, 5, 7, 8, 3, 4, 6 run.
3. A later app follows the rule. It adds no namespace code.

## 6. Verification (k3d)

Run on `homelab-sandbox`, on workers `homelab-cursor-agent-prod-0/1/2` only.

Each PR has a `TEST-PLAN.sh` that runs these checks and prints PASS/FAIL. It
aborts unless the kube context is `k3d-homelab-sandbox` on a local API
endpoint. Phase 1 runs 1, 2, 5, 7, 8, (9), 6; #47 runs 1, 2, 5, 7, 8, 3, 4, (9), 6.

| # | Check | Pass |
|---|-------|------|
| 1 | Fresh cluster, `just provision`, then `plan -detailed-exitcode` | both namespaces Active; plan shows 0 changes |
| 2 | Per-app flag off, `terraform plan` in `examples/complete`. Phase 1: `-var coder_enabled=false` (no app lives in a shared namespace on `master` yet, so this only shows that a flag never reaches the namespaces). #47: `-var backstage_enabled=false`, which #47 passes through `examples/complete` (the real risk: an app *inside* `platform-apps`) | phase 1: changes, none to `kubernetes_namespace_v1.platform_apps` / `platform_system`. #47: Backstage's Terraform objects (ConfigMap `backstage-public`, Tailscale Ingress) are deleted, the namespaces are not |
| 3 | Argo syncs `app-backstage*` | both Applications Synced/Healthy; deploy Available in `platform-apps`; Pocket ID login works (manual) |
| 4 | `kubectl -n platform-apps get deploy backstage -o jsonpath='{.spec.template.spec.serviceAccountName}'`, `kubectl -n platform-apps get sa backstage`, then `kubectl auth can-i get\|list\|watch secrets --as=system:serviceaccount:platform-apps:backstage -n platform-apps` | `backstage`; SA exists with `automountServiceAccountToken: false`; `no` ×3 |
| 5 | `just platform-namespaces-check` | self-test passes (every negative case fails as expected: duplicate name, prefix key, foreign `secretKeyRef` / `envFrom` / secret volume / `imagePullSecrets` / `extraEnvVarsSecrets`, missing `serviceAccount.name`, missing or `"true"` `createNamespace`, `count` on a namespace, literal namespace, unowned TF object, TF object via `local.platform_apps_namespace`, nested `backstage.extraEnvVarsSecrets` / `extraAppConfig`, CRD manifest, `operator` chart); guard prints `ok` on the tree |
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
