# ADR-013: Homepage (gethomepage.dev) as lab dashboard, explicit Ingress annotations

- Status: Accepted
- Date: 2026-10-10
- Deciders: Vitaly Markov
- Related: ADR-002 (ApplicationSet + `features.yaml`), ADR-005 (SOPS operator), ADR-006 (Pocket ID as lab IdP), ADR-012

## Context

One start page linking every lab service with status. Homepage fits: YAML config, groups/bookmarks/widgets, Kubernetes widgets, native OIDC since v2.0, Kubernetes discovery.

Discovery is **read-only**: Homepage lists Ingress / HTTPRoute (ClusterRole get/list) and shows only objects annotated `gethomepage.dev/enabled: "true"`. It never mutates Ingresses, has no "pick up everything" mode and no namespace allowlist; scope can only be narrowed via RBAC or `gethomepage.dev/instance`.

Inventory on `master` (2026-10-10): Atuin (Ingress from chart via Argo), Pocket ID and Coder (Tailscale Ingress in Terraform). Linkding, Plex, Transmission disabled in `features.yaml`. `argocd.tf`, `atuin.tf`, `linkding.tf` to be audited for further Ingresses during implementation.

The ApplicationSet (`argocd/bootstrap/applicationset.yaml`) today passes only `helm.valueFiles`: no `valuesObject`, no Kustomize; directory apps are plain YAML.

## Options

1. **Kyverno mutate policy** (add-if-absent `gethomepage.dev/*` on every Ingress). Fully automatic incl. Terraform Ingresses, but new admission component and Terraform drift. **Deferred**: revisit at 10+ UI services or when Kyverno is adopted for other policies.
2. **Explicit annotations: opt-in block in `features.yaml` rendered by ApplicationSet for Helm apps, `merge()` in Terraform for TF Ingresses.** Chosen.
3. **No discovery**, static `services.yaml`. Simplest, no pod status, duplicate source of truth.

## Decision

### 1. Argo-managed Helm apps: opt-in `homepage` block

`features.yaml` entry gets an optional block (existing fields unchanged; `enabled` stays a string):

```yaml
- name: app-atuin
  enabled: "true"
  homepage:
    name: Atuin
    group: Tools
    icon: atuin.png
    description: Shell history sync
    href: https://atuin.<tailnet>.ts.net
    podSelector: app.kubernetes.io/instance=app-atuin
```

The ApplicationSet already has a single `templatePatch` that writes `spec.sources` (chart + `valueFiles` + `ref: values`). **Decision: no second patch.** The `valuesObject` lines are inserted into that existing patch, inside the Helm source branch, directly after `valueFiles`. Guard uses `hasKey` so `missingkey=error` never trips; because it sits inside the Helm branch, a `homepage` block on a directory app renders nothing instead of a broken Application.

```yaml
# inside the existing templatePatch, Helm source item
          helm:
            valueFiles:
              - ...                      # unchanged
  {{- if and (eq .chart "app-template") (hasKey . "homepage") }}
            valuesObject:
              ingress:
                main:
                  annotations:
                    gethomepage.dev/enabled: "true"
                    gethomepage.dev/name: {{ .homepage.name | toJson }}
                    gethomepage.dev/group: {{ .homepage.group | toJson }}
                    gethomepage.dev/icon: {{ .homepage.icon | toJson }}
                    gethomepage.dev/description: {{ .homepage.description | toJson }}
                    gethomepage.dev/href: {{ .homepage.href | toJson }}
                    gethomepage.dev/pod-selector: {{ .homepage.podSelector | toJson }}
  {{- end }}
```

The application path is hardcoded for the app-template chart (`ingress.main.annotations`). All `homepage.*` fields (`name`, `group`, `icon`, `description`, `href`, `podSelector`) are **required** when the block is present. `podSelector` is the `gethomepage.dev/pod-selector` annotation from §3. Each value is piped through `toJson`. The `if` also requires `chart == app-template`, so a `homepage` block on any other chart renders nothing. Implementation verifies with a local render of `templatePatch` (Go `text/template` + sprig, `missingkey=error`, same as the ApplicationSet controller; not Helm) and, on k3d, by applying the ApplicationSet (`preserveResourcesOnDeletion`) / `argocd appset generate`. Entries without `homepage` render byte-identical to today and `app-atuin` gains only `valuesObject`.

Reach: Helm apps only. Directory (plain YAML) apps and charts without an ingress-annotations value are not covered; they annotate in their own manifests or use static `services.yaml`. Today this reaches only `app-atuin`. The path is hardcoded for app-template; add a second chart when a second Helm app needs it.

### 2. Terraform-managed Ingresses

`pocket-id.tf`, `coder.tf`, `argocd.tf` (and any Ingress found in the audit):

```hcl
annotations = merge(local.tailscale_ingress_annotations, local.homepage_annotations["pocket-id"])
```

`local.homepage_annotations` defined once in `locals.tf`, with explicit `href` and `pod-selector` (TF Ingress names don't match release labels). Argo CD uses `app.kubernetes.io/name=argocd-server` (Helm release name is `argocd`, not `platform-argocd`). No `ignore_changes`.

### 3. Discovery rules

- `gethomepage.dev/href` and `gethomepage.dev/pod-selector` are **required** on every annotated Ingress (short host names like `atuin` don't produce correct links).
- `kubernetes.yaml`: `mode: cluster`, `ingress: true`; no Traefik/Gateway.
- ServiceAccount + ClusterRole (get/list namespaces, pods, nodes, ingresses, metrics) + binding ship with the Homepage app in Git, owned by Argo.
- **RBAC kept as-is for the Kubernetes info widget** (2026-10-25): do not trim or split the ClusterRole. Purpose of each rule:

  | Rule | Needed for |
  | --- | --- |
  | `namespaces`, `pods` (get/list) | Ingress discovery + tile pod status + pod metric association |
  | `nodes` (get/list) | Kubernetes info widget (node list / capacity) |
  | `networking.k8s.io` / `extensions` `ingresses` (get/list) | Service discovery |
  | `metrics.k8s.io` `nodes` | Cluster + per-node CPU/RAM widget |
  | `metrics.k8s.io` `pods` | Per-service tile CPU/RAM |

  Numbers require APIService `v1beta1.metrics.k8s.io` Available on the target cluster. Missing metrics → blank widget numbers; do not install metrics-server as part of enabling the widget.

### 4. Homepage deployment and ingress

- Rollout: Homepage is always deployed — Terraform always creates the `homepage` namespace, `homepage-public` ConfigMap, and Tailscale Ingress (no `homepage_enabled` toggle), and `app-homepage` is `enabled: "true"` in Git so the first apply deploys the Homepage pod. `Secret/homepage-oidc` is created only when `pocketid_oidc_enabled` is also true; Deployment `secretKeyRef`s to that Secret are `optional: true` so the pod is Ready with an empty client id. `HOMEPAGE_AUTH_ENABLED` stays `true` even then. k3d with Homepage v2.4.0 showed the pod Ready but unusable: unauthenticated `/api/services` (and `/`) return **307** to `/auth/signin` until apply 2 creates `homepage-oidc` and Reloader restarts the pod.
- Argo CD app at wave 10 (after Pocket ID at 5), deployed from official manifests under `apps/homepage/` (no unofficial chart), image tag pinned, 1 replica.
- Host: Tailscale Ingress `homepage` created in Terraform (`homepage.tf`), same pattern as Pocket ID / Coder, so Ingress, OIDC client and URL live together. `HOMEPAGE_EXTERNAL_URL=https://homepage.<tailnet>.ts.net`, `HOMEPAGE_ALLOWED_HOSTS=homepage.<tailnet>.ts.net,$(MY_POD_IP):3000`.
- `services.yaml` and `bookmarks.yaml` stay empty lists (no invented TrueNAS/router hrefs). `widgets.yaml` holds Open-Meteo (no API key) and the Kubernetes info widget (cluster + per-node CPU/RAM). Discovered service tiles still come from Ingress annotations.

### 5. Auth and secrets

- Terraform creates `pocketid_client.homepage` (callback `https://homepage.<tailnet>.ts.net/api/auth/callback/homepage-oidc`) and group `homepage-users` restricted on the client; the client secret is seeded into a Kubernetes Secret by Terraform at create time (as ADR-012/ADR-005 do for Pocket ID clients).
- `HOMEPAGE_AUTH_SECRET` (≥32 chars) in a SopsSecret. Weather uses Open-Meteo (no API key); do not put third-party weather keys in ConfigMap YAML.
- Env: `HOMEPAGE_AUTH_ENABLED=true` always (including before `homepage-oidc` exists), `HOMEPAGE_OIDC_ISSUER`, `HOMEPAGE_OIDC_CLIENT_ID`, `HOMEPAGE_OIDC_CLIENT_SECRET` (from Secret), `HOMEPAGE_OIDC_AUTO_LOGIN=true`; scope stays default `openid email profile`. An empty OIDC client id does **not** open the dashboard; v2.4.0 still serves only `/auth/signin`.
- Homepage does no claim filtering; access control is the Pocket ID group only.

## Consequences

- + No new platform component; every link and annotation visible in Git; no drift suppression.
- − Helm-only reach for automatic injection; Terraform Ingresses edited by hand.
- Kyverno remains the deferred alternative.
- After apply 1 the Homepage pod is Ready (`optional` OIDC refs) but login stays on (`HOMEPAGE_AUTH_ENABLED=true`). k3d (Homepage v2.4.0) returned **307** to `/auth/signin` for unauthenticated `/` and `/api/services`; the dashboard and pod list are **not** reachable without OIDC. The gap until apply 2 is an unusable sign-in page, not unauthenticated exposure.
- Bootstrap: apply 1 deploys a Ready Homepage that only serves `/auth/signin` (Homepage always on in Terraform + Argo `app-homepage` enabled, OIDC refs optional, auth still enabled). Argo deploys Pocket ID. Apply 2 with `pocketid_oidc_enabled` creates the client and `Secret/homepage-oidc`. Do not rely on ApplicationSet sync-waves to order Reloader vs Homepage (no Progressive Syncs). [ADR-015](ADR-015-stakater-reloader.md) Reloader (`syncAfterRestart`) restarts Homepage when that Secret exists or appears so OIDC env is picked up; a manual rollout is break-glass only.

## Acceptance

1. `kubectl get ingress -A -o jsonpath='{range .items[*]}{.metadata.annotations["gethomepage.dev/enabled"]}:{.metadata.name}{"\n"}{end}' | grep true` returns exactly the Atuin, Pocket ID, Coder, and Argo CD Ingresses; each has `href` and `pod-selector`.
2. Each tile's link opens the correct service; each tile shows pod status.
3. User in `homepage-users` logs in via Pocket ID; a Pocket ID user outside the group is denied.
4. `kubectl get deploy homepage -o yaml` contains no secret literals in `env` (only `secretKeyRef` / `envFrom`).
5. Adding a test Helm app with a `homepage` block to `features.yaml` makes it appear without other edits; an app without the block renders an unchanged Application.
