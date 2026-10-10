# ADR-013: Homepage (gethomepage.dev) as lab dashboard, explicit Ingress annotations

- Status: Proposed
- Date: 2026-10-10
- Deciders: Vitaly Markov
- Related: ADR-002 (ApplicationSet + `features.yaml`), ADR-005 (SOPS operator), ADR-006 (Pocket ID as lab IdP), ADR-012

## Context

One start page linking every lab service with status. Homepage fits: YAML config, groups/bookmarks/widgets, Kubernetes widgets, native OIDC since v2.0, Kubernetes discovery.

Discovery is **read-only**: Homepage lists Ingress / HTTPRoute (ClusterRole get/list) and shows only objects annotated `gethomepage.dev/enabled: "true"`. It never mutates Ingresses, has no "pick up everything" mode and no namespace allowlist; scope can only be narrowed via RBAC or `gethomepage.dev/instance`.

Inventory on `master` (2026-10-10): Atuin (Ingress from chart via Argo), Pocket ID and Coder (Tailscale Ingress in Terraform). Linkding, Plex, Transmission disabled in `features.yaml`. `argocd.tf`, `atuin.tf`, `linkding.tf` to be audited for further Ingresses during implementation.

The ApplicationSet (`argocd/bootstrap/applicationset.yaml`) today passes only `helm.valueFiles`: no `valuesObject`, no Kustomize; directory apps are plain YAML. Ingress annotation paths differ per chart (app-template `ingress.main.annotations`, Coder `coder.ingress.annotations`).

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
    annotationsPath: [ingress, main, annotations]   # chart-specific, list of keys
    name: Atuin
    group: Tools
    icon: atuin.png
    description: Shell history sync
    href: https://atuin.<tailnet>.ts.net
    podSelector: app.kubernetes.io/instance=app-atuin  # verify label on live pods
```

The ApplicationSet already has a single `templatePatch` that writes `spec.sources` (chart + `valueFiles` + `ref: values`). **Decision: no second patch.** The `valuesObject` lines are inserted into that existing patch, inside the Helm source branch, directly after `valueFiles`. Guard uses `hasKey` so `missingkey=error` never trips; because it sits inside the Helm branch, a `homepage` block on a directory app renders nothing instead of a broken Application.

```yaml
# inside the existing templatePatch, Helm source item
          helm:
            valueFiles:
              - ...                      # unchanged
  {{- if hasKey . "homepage" }}
  {{- $h := .homepage }}
  {{- $v := dict
        "gethomepage.dev/enabled" "true"
        "gethomepage.dev/name" $h.name
        "gethomepage.dev/group" $h.group
        "gethomepage.dev/icon" $h.icon
        "gethomepage.dev/description" $h.description
        "gethomepage.dev/href" $h.href
        "gethomepage.dev/pod-selector" $h.podSelector }}
  {{- range $k := reverse $h.annotationsPath }}{{ $v = dict $k $v }}{{ end }}
            valuesObject: {{ toJson $v }}
  {{- end }}
```

`annotationsPath` is a list folded right-to-left into a nested map (`[ingress, main, annotations]` → `{ingress: {main: {annotations: {...}}}}`); verified with Go + Sprig under `missingkey=error` (keys containing `/` are quoted by `toJson`). All `homepage.*` fields (`annotationsPath`, `name`, `group`, `icon`, `description`, `href`, `podSelector`) are **required** when the block is present. Implementation verifies with `argocd appset generate` that entries without `homepage` render byte-identical to today and `app-atuin` gains only `valuesObject`.

Reach: Helm apps only. Directory (plain YAML) apps and charts without an ingress-annotations value are not covered; they annotate in their own manifests or use static `services.yaml`. Today this reaches only `app-atuin`.

### 2. Terraform-managed Ingresses

`pocket-id.tf`, `coder.tf` (and any Ingress found in the audit):

```hcl
annotations = merge(local.tailscale_ingress_annotations, local.homepage_annotations["pocket-id"])
```

`local.homepage_annotations` defined once, with explicit `href` and `pod-selector` (TF Ingress names don't match release labels). No `ignore_changes`.

### 3. Discovery rules

- `gethomepage.dev/href` and `gethomepage.dev/pod-selector` are **required** on every annotated Ingress (short host names like `atuin` don't produce correct links).
- `kubernetes.yaml`: `mode: cluster`, `ingress: true`; no Traefik/Gateway.
- ServiceAccount + ClusterRole (get/list namespaces, pods, nodes, ingresses, metrics) + binding ship with the Homepage app in Git, owned by Argo.

### 4. Homepage deployment and ingress

- Argo CD app at wave 10 (after Pocket ID at 5), deployed from official manifests under `apps/homepage/` (no unofficial chart), image tag pinned, 1 replica.
- Host: Tailscale Ingress `homepage` created in Terraform (`homepage.tf`), same pattern as Pocket ID / Coder, so Ingress, OIDC client and URL live together. `HOMEPAGE_EXTERNAL_URL=https://homepage.<tailnet>.ts.net`, `HOMEPAGE_ALLOWED_HOSTS=homepage.<tailnet>.ts.net,$(MY_POD_IP):3000`.
- Static links without Ingress (TrueNAS, router) in `services.yaml` / `bookmarks.yaml` ConfigMap.

### 5. Auth and secrets

- Terraform creates `pocketid_client.homepage` (callback `https://homepage.<tailnet>.ts.net/api/auth/callback/homepage-oidc`) and group `homepage-users` restricted on the client; the client secret is seeded into a Kubernetes Secret by Terraform at create time (as ADR-012/ADR-005 do for Pocket ID clients).
- `HOMEPAGE_AUTH_SECRET` (≥32 chars) and widget API keys in a SopsSecret.
- Env: `HOMEPAGE_AUTH_ENABLED=true`, `HOMEPAGE_OIDC_ISSUER`, `HOMEPAGE_OIDC_CLIENT_ID`, `HOMEPAGE_OIDC_CLIENT_SECRET` (from Secret), `HOMEPAGE_OIDC_AUTO_LOGIN=true`; scope stays default `openid email profile`.
- Homepage does no claim filtering; access control is the Pocket ID group only.

## Consequences

- + No new platform component; every link and annotation visible in Git; no drift suppression.
- − Helm-only reach for automatic injection; per-app `annotationsPath`; Terraform Ingresses edited by hand.
- Kyverno remains the deferred alternative.

## Acceptance

1. `kubectl get ingress -A -o json | jq '.items[] | select(.metadata.annotations["gethomepage.dev/enabled"]=="true") | .metadata.name'` returns exactly the Atuin, Pocket ID and Coder Ingresses (names as on master, e.g. `app-atuin`); each has `href` and `pod-selector`.
2. Each tile's link opens the correct service; each tile shows pod status.
3. User in `homepage-users` logs in via Pocket ID; a Pocket ID user outside the group is denied.
4. `kubectl get deploy homepage -o yaml` contains no secret literals in `env` (only `secretKeyRef` / `envFrom`).
5. Adding a test Helm app with a `homepage` block to `features.yaml` makes it appear without other edits; an app without the block renders an unchanged Application.
