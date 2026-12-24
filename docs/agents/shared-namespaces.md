# Agent notes: shared namespaces review (ADR-019)

Moved verbatim from `AGENTS.md` (loaded lazily; `AGENTS.md` links here).

Shared namespaces ([ADR-019](../decisions/ADR-019-shared-platform-namespaces.md)):
new apps go into `platform-apps` (apps people open) or `platform-system`
(things other apps depend on). Terraform owns both in `terraform/namespaces.tf`
with no `count`, no flag and no `prevent_destroy`. Reference them as
`kubernetes_namespace_v1.platform_apps.metadata[0].name`, never by literal or
`local.platform_*_namespace` (exception to Namespace naming below: the local
carries no dependency, so create/destroy order breaks).
A shared namespace has no runtime Secret isolation: any pod in it can mount
any Secret in it, so review is the only wall. Check every change there:

- Every object an app creates or references is `<app>` or `<app>-*`
  (`kube-root-ca.crt` is fine): no other app's Secret, ConfigMap or
  ServiceAccount via `secretKeyRef`, `envFrom`, volumes, `imagePullSecrets`,
  `existingSecret` or `extraEnvVars*`.
- The Argo entry sets `createNamespace: "false"` and its own
  `serviceAccount.name: <app>`; no manifest sets another `metadata.namespace`.
  **Exception (ADR-026):** `app-verdaccio` is `sourceKind: directory` (own
  chart at `helm/charts/verdaccio`); the chart hard-codes ServiceAccount
  `verdaccio`. The ApplicationSet template cannot set `serviceAccount.name`.
- No two apps share a name, and no app key starts with `<other-key>-`.
- The namespaces live only in `terraform/namespaces.tf` (no `count` or
  `for_each`) and are referenced via
  `kubernetes_namespace_v1.platform_*.metadata[0].name`, not literals or locals.
- No operator whose CRs carry finalizers (see below); a CRD manifest or an
  operator chart in the entry is the sign to check.
- No Role or ClusterRole in the entry (including chart RBAC and
  `extraManifests`) that grants `get`, `list` or `watch` on `secrets` in the
  shared namespace, with no `resourceNames` limit to the app's own `<app>-*`
  Secrets; a wildcard resource or verb counts too.
  **Exception (ADR-019 / ADR-015 Decision 6, the owner 2026-10-25 «Так, робимо
  виключення для reloader»; 2026-10-26 «Даю дозвіл на всі три питання»):
  Stakater Reloader only.** Chart 2.2.18 namespaced Role (cannot be narrowed
  via values): `get`/`list`/`watch` Secrets and ConfigMaps;
  `list`/`get`/`update`/`patch` Deployments, DaemonSets, StatefulSets;
  `list`/`get` CronJobs; `create`/`delete`/`list`/`get` Jobs; `create`/`patch`
  Events; no ClusterRole. Same Role in `homepage`, `platform-apps`, and
  `reloader`. Keep `watchGlobally: false`. Do not copy this Role onto
  another app SA.

**Exception (ADR-037): the OIDC client CRs.** An app in `platform-apps` may carry
its own `PocketIDOIDCClient` `<app>` and `PocketIDUserGroup` `<app>-users` (or
`<app>-admins`) in its values; the operator writes only `<app>-oidc` next to them,
so the `<app>` / `<app>-*` rule holds. Argo row `platform-pocket-id-clients`
(local chart `helm/charts/pocket-id-clients`) is the one entry that sets another
`metadata.namespace`: it renders the clients of LiteLLM and Hermes in
`platform-apps`, whose charts cannot carry them. The operator itself lives in `pocket-id-operator-system`, not here. The CRs
carry finalizers: the operator must be alive when `platform-apps` is deleted
(`terraform/namespaces.tf` already destroys it before Argo CD).

Operators whose CRs carry finalizers never go there; each gets its own
`<operator>-system` namespace (a Terraform-managed one is added to the
namespaces' `depends_on`), so destroy does not hang or cycle.

