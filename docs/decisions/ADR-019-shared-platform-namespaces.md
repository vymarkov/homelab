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

The prod cluster (`admin@homelab-talos`, Talos v1.14.0, k8s v1.36.0) runs only
flannel (`ghcr.io/siderolabs/flannel:0.28.9`). Flannel does not enforce
NetworkPolicy. k3s/k3d enforces it with embedded kube-router, so a k3d test says
nothing about prod. Checked read-only on 2026-10-24.

## Decision

1. **Placement rule, new apps only.**
   - `platform-system`: things other apps depend on (IdP such as Pocket ID,
     operators, controllers, databases).
   - `platform-apps`: apps people open in a browser (Backstage, Homepage-like,
     Linkding-like).
   - The Argo name prefix (`app-*` / `platform-*`) is not the criterion.
     Coder has the `platform-` prefix but is a human-facing app.
   - Existing apps stay where they are.
2. **Terraform owns both namespaces** in `terraform/namespaces.tf`. They are
   always created: no `count`, no flag, `lifecycle { prevent_destroy = true }`.
   Argo entries in these namespaces set `createNamespace: "false"`. A per-app
   flag (for example `backstage_enabled = false`) never deletes a shared namespace.
3. **Isolation inside a shared namespace.**
   - Each app has its own ServiceAccount, with `automountServiceAccountToken: false`
     unless the app calls the Kubernetes API.
   - No app gets a Role that can `get`/`list` Secrets.
   - Every app resource (Secret, ConfigMap, ServiceAccount, Service, Ingress) is
     named `<app>` or `<app>-*`.
   - `scripts/check-platform-namespaces.sh` (CI) fails on a name collision between apps.
4. **NetworkPolicy is written but off.** Default-deny ingress per shared
   namespace plus a per-app allow, behind `network_policies_enabled = false`.
   It is turned on by a separate CNI ADR.
5. **First consumer: Backstage (PR #47)** goes straight into `platform-apps`.
   `kubernetes_namespace_v1.backstage` is removed. This ADR's namespaces land
   before #47 or inside it.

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

## Consequences

### Positive

- A new app adds no namespace code. It sets `namespace: platform-apps` and
  `createNamespace: "false"`.
- Turning an app off cannot delete another app's namespace.

### Risks

- **Weaker isolation.** Apps share one namespace, and nothing on prod blocks
  pod-to-pod traffic. Per-app ServiceAccounts, no Secret-reading Roles and the
  name guard are the only walls until the CNI ADR.
- **`prevent_destroy` blocks every destroy plan of the root module**, not just
  the namespaces. It breaks `just destroy` (`examples/complete`, which runs
  `apply -destroy`) and the "Terraform destroy" step in
  `.github/workflows/dr-test.yaml` (`terraform-dr`). In DR the step fails quietly
  (`continue-on-error`) and leaves stale remote state. Both must first run
  `terraform state rm` on the two namespaces, then destroy as before. Sandbox
  teardown otherwise is `k3d cluster delete`.
- AGENTS.md says no `kubernetes_namespace_v1` for Helm-managed namespaces, and
  Coder is the exception. These two namespaces become a second exception.
  Update AGENTS.md.

## Implementation notes

| Phase | What | Where |
|-------|------|-------|
| 1 | `namespaces.tf`, `network-policies.tf` (off), the guard script and its CI step, the destroy fixes, AGENTS.md | this ADR's PR, or PR #47 |
| 2 | Backstage moves to `platform-apps`, ADR-018 text updated | PR #47 |
| 3 | k3d verification (spec §6) | `homelab-sandbox` on `homelab-cursor-agent-prod-0/1/2` |

Out of scope:
- moving existing apps;
- moving CNPG out of `postgresql` (a data migration with backup, done separately);
- replacing the CNI and turning NetworkPolicy on;
- ResourceQuota and LimitRange.
