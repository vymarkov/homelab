---
name: adding-an-app
description: Use when adding a new app, service, operator or Helm chart to k8s-homelab — a new row in argocd/config/features.yaml, a new argocd/apps/<app>/ or argocd/platform/<x>/, a new terraform/<app>.tf or <app>_enabled variable, a new namespace, CNPG database, Pocket ID OIDC client or Homepage tile for an app.
---

# Adding an app

## Overview

Every shape of app already exists in this repo. **Copy the closest
reference implementation and rename it** — do not design from scratch and do
not rediscover the wiring by reading the whole repo. This skill gives the
decisions, the reference to copy, and the touchpoints that are easy to miss.

## 1. Decide

| Question | Rule |
|---|---|
| Who installs it? | An Argo CD row in `argocd/config/features.yaml` (ADR-002/003). Terraform `helm_release` only when Terraform must seed something before Argo syncs (e.g. sops-secrets-operator needs the age key). Never `kubernetes_manifest` for day-2 objects (CRD chicken-egg). |
| Namespace? | App people open → `platform-apps`; something other apps depend on → `platform-system` (ADR-019; run [shared-namespaces.md](../../../docs/agents/shared-namespaces.md)). Operator whose CRs carry finalizers, or with cluster-wide Secret RBAC → its own `<operator>-system`. Terraform creates the ns → `createNamespace: "false"` on the row. |
| On where? | Base row `enabled: "false"`; turn it on per cluster with `name` + `enabled` in `features.k3d.yaml` / `features.prod.yaml`. `examples/complete/main.tf` turns the Terraform side on with a literal `<app>_enabled = true`. |
| ADR? | Yes for a new app (`writing-an-adr` skill), and an amendment when an existing ADR rejected the tool. |

## 2. Copy the reference

| Shape | Reference | List its touchpoints |
|---|---|---|
| Web app: CNPG DB + Pocket ID + Homepage tile + Tailscale Ingress in `platform-apps` | One-Time Secret (ADR-028) | `git grep -il onetimesecret -- . ':!docs/superpowers' ':!docs/decisions' ':!CHANGELOG.md'` |
| App in its own namespace with Reloader | Atuin | `git grep -il atuin -- . ':!docs/superpowers' ':!docs/decisions' ':!CHANGELOG.md'` |
| Operator, Helm chart via Argo | `platform-cnpg-operator`, `platform-reloader` | `git grep -l platform-reloader` |
| Operator, Terraform-owned namespace, Kustomize | `platform-cloudflare-operator` (ADR-036) | `git grep -l cloudflare-operator` |

Each hit is a touchpoint: decide per hit whether your app needs the same
change. Skip what does not apply (prod/DR files when the app is k3d-only).

## 3. Touchpoints that are easy to miss

- **CI allowlists.** `scripts/check-features-overlays.sh` fails when k3d or
  prod gains an app that `master` does not have: add the new row names to the
  `allowed.json` / `prod-allowed.json` lists **and** the matching
  `select(.name != …)` filters next to them. Only the blocks that compare
  against `master` (`--against`); the earlier base-vs-overlay block must keep
  a row that is on in the base. The names stay until a later PR removes them.
- **Homepage tile** goes in the chart values (`ingress.main.annotations`
  `gethomepage.dev/*`, href via `.Values.global.tsSuffix`), not a `homepage:`
  block in `features.yaml` — `check-homepage-appset.sh` allows that block
  only on `app-atuin`. Add the app's assertions there, like OTS.
- **Secrets (ADR-005, #119; REQUIRED SUB-SKILL: `changing-app-secrets`).** App SopsSecret in `argocd/apps/<app>/secrets/`
  wired by `secretsPath` on the row (no separate `*-secrets` Application).
  Commit a `*.yaml.example` template **and** the `*.enc.yaml` made by
  `just secrets-init` (one run, so the role and the URI share the password).
  Then bump the template count in `scripts/test-secrets-init.sh`, add
  `<APP>_DATABASE_URI` to the header of `scripts/secrets-init.sh`, and add the
  Secret to the contract table in `docs/sops-age-secrets.md`.
- **Database.** One full URI in one Secret key (AGENTS.md hard rule). Database
  CR + role SopsSecret under `argocd/<app>/` as a directory row in namespace
  `postgresql`; role entry in `argocd/platform/cnpg-cluster/values.yaml`
  `cluster.cluster.roles` (upstream values sit under the wrapper chart's
  `cluster:` key). That values file is shared by prod: a role whose
  `passwordSecret` does not exist there is a prod risk — ask before shipping a
  role for a k3d-only app.
- **app-template 4.6.2.** Its schema rejects `optional` in
  `env.valueFrom.secretKeyRef`; read an optional Secret with `envFrom`
  `secretRef` + `optional: true`. A second controller (e.g. a backup
  CronJob) renames the first one's objects to `<release>-main`; set
  `controllers.main.forceRename: <release>` so the Deployment is not replaced.
- **Reloader.** `secret.reloader.stakater.com/reload` /
  `configmap.reloader.stakater.com/reload` listing every Secret/ConfigMap the
  workload reads, on the **workload** metadata (app-template:
  `controllers.<name>.annotations`).
- **Pocket ID (ADR-037).** A `PocketIDUserGroup` and a `PocketIDOIDCClient` in the
  app's own values, both with `argocd.argoproj.io/sync-options:
  Prune=false,Delete=false`, and `waitForCrds: "true"` on its row. Copy
  `argocd/apps/onetimesecret/values.yaml` (app-template `rawResources`; the row
  also sets `pocketIdClient: "true"` for the adoption switch) or
  `argocd/apps/coder/values.yaml` (another chart: the CRs as template text in
  `pocketIdOidc`, the row sets `clusterParams: "true"` for `global.*`). **Never
  add a new client to `helm/charts/pocket-id-clients`** (owner decision,
  2026-12-24): when the app's chart has no templated extra-objects list, run the
  app on `app-template` (as vaultwarden does) instead. That chart keeps only its
  four legacy clients (Argo CD, Homepage, LiteLLM, Hermes) until they move.
  Run `scripts/check-pocket-id-clients.sh`.
  Pocket ID OIDC itself is always on. No `pocketid_*`
  resource and no Terraform-seeded `*-oidc` Secret: the operator writes the
  Secret. Consumers with a required `secretKeyRef` wait for it.
- **Terraform side.** `<app>_enabled` (default `false`) in
  `terraform/variables.tf`; every resource `count`-gated on it;
  `terraform/network-policies.tf` ingress from `tailscale-system` when the
  app has an Ingress. Namespaces: reference
  `kubernetes_namespace_v1.platform_apps.metadata[0].name`, never a literal.
  An app with no Terraform flag gates its NetworkPolicy on
  `network_policies_enabled` alone (`playwright_mcp_allow_ingress`, ADR-058).
- **Config vs Secrets (required).** Every setting the app reads must be
  settable from Kubernetes objects in Git, never baked into the image
  (container `args` in values are fine, as OTS's oauth2-proxy does). Sort each
  env var before writing values:

  | Kind | Example | Where it goes |
  |---|---|---|
  | Non-secret config | `PORT=3000`, hostnames, issuer URLs, bucket names, regions, TLS flags | Through Argo CD first: literal `env` value in `argocd/apps/<app>/values.yaml`, per-cluster in `values-k3d.yaml` / `values-prod.yaml` or a templated `env` value built from `global.*` (`tsSuffix`, `baseDomain`; app-template `tpl`s env values), or a ConfigMap the chart renders (app-template `configMaps:`; else `rawResources:` like `t3-relay`) read by `configMapKeyRef` / `envFrom.configMapRef`. A loose ConfigMap file in `argocd/apps/<app>/` is **not** synced: a helm row applies only the chart, values and `secretsPath` |
  | Secret | `PG_CONN_URL`, passwords, API keys, tokens, OIDC client secrets | Secret key read by `secretKeyRef` / `envFrom.secretRef`; the Secret comes from a SopsSecret (or a TF-seeded Secret per ADR-006) |

  ```yaml
  env:
    PORT: "3000"                      # config: plain value
    OIDC_ISSUER: "https://pocket-id{{ .Values.global.tsSuffix }}.{{ .Values.global.baseDomain }}"  # per-cluster config
    PG_CONN_URL:
      valueFrom:
        secretKeyRef: {name: <app>, key: PG_CONN_URL}
  ```

  A non-secret never goes in a Secret (Terraform creates
  `kubernetes_secret_v1` only for real secrets); a secret never goes in a
  ConfigMap, values or Terraform.

  **Argo CD first, Terraform last.** Config lives in Git under the app's
  Argo CD source (ADR-033). `global.{tsSuffix,baseDomain}` reach only
  app-template apps and directory rows with `clusterParams: "true"`
  (ADR-035). A Terraform ConfigMap `<app>-config` is for a value Argo CD
  cannot express — e.g. a per-cluster host for a chart that gets no
  `global.*` (`forgejo-public`, ADR-043), or one that exists only in
  Terraform state. **Ask the human before adding one**, with that reason.
  List any ConfigMap in the Reloader annotation. If the upstream app cannot
  read a setting from env or a mounted file, stop and ask before working
  around it.
- **Prod overlay size.** `scripts/check-verdaccio.sh` pins the number of rows
  in `features.prod.yaml`; enabling an app in prod means updating that count
  and the prod allowlists in `check-features-overlays.sh`.
- **Examples.** `examples/complete/main.tf` literal `true` (pair it with the
  k3d overlay so the workload is on too) and a row in
  `examples/complete/README.md` "Ready defaults". **Ask before** adding any
  `variable` under `examples/`; new variables in `terraform/variables.tf`
  (default `false`) and `examples/disaster-recovery/` (usually off) are fine.
  Kept off in `examples/complete` on purpose: greenfield chicken-egg flags
  (`argocd_root_app_enabled`, `tailscale_dnsconfig_enabled`), shared cross-cluster names
  (`github_actions_runners_enabled`), and anything the ADR marks opt-in for
  k3d. Ask before adding another exception.
- **Docs.** `TODO.md`; `docs/oidc-pocket-id.md` and
  `docs/testing/ui-checks.md` when the app has a login.
- **Cluster prerequisites.** For each new kind of object ask what controller
  or CRD it needs ([cluster-prereqs.md](../../../docs/agents/cluster-prereqs.md)).
- **Pod resource binding (ADR-060).** Verify CPU and memory requests and
  limits for application containers and native sidecars. Put the app's
  binding with the app itself, off by default: its `values.yaml`
  (`rawResources.resource-policy` with `enabled: false` on `app-template`),
  its local chart (template gated on `resourcePolicy.enabled`), a
  `resource-policy-binding.yaml` listed in its `kustomization.yaml` only when
  enabled, or, for an upstream chart with no extra-object field, a wrapper
  chart in `helm/charts/<app>/` that vendors it as its dependency (row uses
  `chartPath`; upstream values move under the dependency key). A workload
  Terraform installs carries it in its `helm_release` (chart `extraObjects`
  or a wrapper chart) behind `pod_resource_policy_bindings`. There is no
  separate bindings directory
  ([ADR-060 rule](../../../docs/decisions/ADR-060-pod-resource-admission-policy.md#decision)).
  Enable it in its own revision after verifying its scope and rollout, and
  add it to `scripts/check-pod-resource-policy.sh`.

## Terraform `helm_release` path (only when step 1 picked it)

`terraform/<component>.tf` with the namespace in its own `locals {}`;
`<component>_enabled` (default `false`) in `terraform/variables.tf`; every
resource `count = var.<component>_enabled ? 1 : 0`; `create_namespace = true`
on the `helm_release` (no separate `kubernetes_namespace` unless Terraform
writes into it first); wire the flag through `examples/complete/main.tf`
(literal `true`) and `examples/disaster-recovery/main.tf` if it takes part in
DR tests. Local charts under `helm/charts/`: bump `Chart.yaml` `version`.

## 4. Prove it

**REQUIRED SUB-SKILL:** `testing-app-changes` — static checks, live k3d
verify, PR evidence, post-merge sandbox reset.

## Red flags — STOP

| Thought | Reality |
|---|---|
| "I'll add an `examples/complete` variable to toggle it" | Literal `true` in `main.tf`; ask before any new examples variable. |
| "Install the CRs with `kubernetes_manifest`" | Day-2 objects go through Argo (ADR-003). |
| "Put the operator in `platform-system`" | Finalizers / cluster-wide Secret RBAC → own `<operator>-system`. |
| "Separate `app-<x>-secrets` Application" | `secretsPath` on the app row (#119). |
| "`DB_HOST` + `DB_PASSWORD` env vars" | One URI in one Secret key. |
| "`PORT` / the URI is fine hard-coded in the image" | Config from values/ConfigMap, secrets from a Secret; every setting must be settable from Kubernetes. |
| "A Terraform ConfigMap is quicker for this setting" | Values / overlay / committed ConfigMap via Argo CD; Terraform only after asking. |
| "Put `PORT` in the app Secret too, it is simpler" | Non-secrets go in values or a ConfigMap; Secrets hold only secrets. |
| "Inline the password in values / Terraform" | SopsSecret only; exceptions are listed in [secret-exceptions.md](../../../docs/agents/secret-exceptions.md) — ask before adding one. |
| "CI will tell me what I missed" | Only for the allowlists. Reloader, Pocket ID gating and prod roles fail at runtime. |
