# ADR-013: Homepage (gethomepage.dev) as lab dashboard, explicit Ingress annotations

- Status: Proposed
- Date: 2026-10-10
- Deciders: Vitaly Markov
- Related: ADR-002 (Argo CD ApplicationSet + features.yaml), ADR-005 (SOPS operator), ADR-006 (Pocket ID as lab IdP)

## Context

We want one start page that links every lab service (Argo CD, Pocket ID, Coder, Atuin, and later Linkding, Plex, Transmission) with status and basic widgets.

Homepage (https://gethomepage.dev) fits: YAML config, groups/bookmarks/widgets, Kubernetes widgets, native OIDC since v2.0, and Kubernetes service discovery.

Homepage discovery is **read-only**: it lists Ingress / IngressRoute / HTTPRoute (ClusterRole get/list) and shows only objects annotated `gethomepage.dev/enabled: "true"`. It never mutates Ingresses, and there is no "pick up every Ingress" mode or namespace allowlist/denylist in config; scope can only be narrowed with RBAC (Role per namespace instead of ClusterRole) or the `gethomepage.dev/instance` annotation.

Goal: avoid hand-annotating every new app.

Current inventory on `master` (per Coder, 2026-10-10): three enabled UI services.
- Atuin: Ingress from Argo (`values.yaml`).
- Pocket ID, Coder: Tailscale Ingress created by Terraform.
- Linkding, Plex, Transmission: disabled in `features.yaml`.
So 3 Ingresses today, 6 if those apps are enabled. Other Terraform Ingresses not yet audited.

## Options

1. **Kyverno mutate policy** adds `gethomepage.dev/*` to every Ingress (namespace allowlist or label), add-if-absent so Git values win.
   - + Fully automatic, also covers Terraform-created Ingresses (admission webhook sees every create).
   - − New platform component (Kyverno not in repo); Terraform will see drift on mutated annotations and needs `lifecycle { ignore_changes }`; another admission webhook in the critical path.
   - Argo: live-only annotations are normally not reported as drift (fields absent from desired state are ignored) — to verify in implementation; add `ignoreDifferences` only if needed.
2. **Explicit annotations, templated by ApplicationSet** (chosen).
3. **No discovery**: generate `services.yaml` from `features.yaml` into a ConfigMap.
   - + No RBAC; − no auto pod status, duplicate source of truth.

## Decision

Option 2, Kyverno (option 1) recorded as the deferred alternative.

- Deploy Homepage as an Argo CD app (wave 10, after Pocket ID at wave 5) from the official manifests (or the unofficial Helm chart pinned by version), `kubernetes.yaml: mode: cluster`, `ingress: true`.
- Argo apps: the ApplicationSet template injects `gethomepage.dev/enabled|name|group|icon|description` per app from `features.yaml` (Kustomize `commonAnnotations` / Helm ingress annotation values). Adding a new app to `features.yaml` = it appears on the dashboard; per-app overrides stay in its values.
- Atuin: annotations in its `values.yaml` (or via the template above).
- Pocket ID, Coder: annotations added to the Terraform Tailscale Ingress resources.
- Static links that have no Ingress (e.g. TrueNAS, router) go in `services.yaml` / `bookmarks.yaml` in the Homepage ConfigMap.

### Auth

Native OIDC with Pocket ID as IdP:
- `HOMEPAGE_AUTH_ENABLED=true`, `HOMEPAGE_EXTERNAL_URL=https://<homepage-host>`, `HOMEPAGE_OIDC_ISSUER=https://<pocket-id-host>`, `HOMEPAGE_OIDC_CLIENT_ID`, optional `HOMEPAGE_OIDC_AUTO_LOGIN=true`.
- Pocket ID client callback: `https://<homepage-host>/api/auth/callback/homepage-oidc`.
- Homepage does no claim/group authorization; restrict access with Pocket ID allowed user groups on the client.
- Issuer URL must be reachable from the pod (Pocket ID `INTERNAL_APP_URL` if needed).

### Secrets (ADR-005)

`HOMEPAGE_AUTH_SECRET` (≥32 chars), `HOMEPAGE_OIDC_CLIENT_SECRET` and any widget API keys come from a **SopsSecret**, mounted via `envFrom`. No secrets in annotations (`widget.headers.*`) or ConfigMaps.

### Gotchas

- `HOMEPAGE_ALLOWED_HOSTS` must include the public host and `$(MY_POD_IP):3000` (probe); never `*`.
- Pin the image tag (docs default to `:latest` + `Always`).
- Discovered services render above `services.yaml` entries, no fixed order; use `weight`.
- Traefik IngressRoute discovery needs `gethomepage.dev/href`.
- Multiple replicas need sticky sessions; run 1 replica.
- ClusterRole grants cluster-wide list on ingresses/pods/nodes; acceptable for the lab.

## Consequences

- + No new platform component; everything visible in Git; works today for 3–6 services.
- − Terraform-managed Ingresses need manual annotation edits; anything outside the template must be annotated by hand.
- Revisit Kyverno when there are 10+ UI services or Kyverno is adopted for other policies.

## Acceptance

- Homepage synced by Argo, login via Pocket ID works, unauthorized Pocket ID user blocked.
- Atuin, Pocket ID, Coder appear via discovery; enabling an app in `features.yaml` makes it appear without extra edits.
- Secrets only from SopsSecret.
