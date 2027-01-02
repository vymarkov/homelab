# cloudflare-operator (ADR-036)

Argo `platform-cloudflare-operator` installs
[adyanth/cloudflare-operator](https://github.com/adyanth/cloudflare-operator)
**v0.14.0** (commit `82772f50`) from upstream Kustomize pieces at that tag.
It always runs. With no `ClusterTunnel` / `Tunnel` it idles.

The public edge (`ClusterTunnel` + Atuin `TunnelBinding`) is a separate app,
`platform-cloudflare-public-edge` (`helm/charts/cloudflare-public-edge`). It
renders nothing until Terraform sets `cloudflare_api_token`
([ADR-036](../../../docs/decisions/ADR-036-cloudflare-operator-atuin-public.md)).

## Custom bits: re-check on every upgrade

Upstream `config/default` enables the conversion webhook and cert-manager.
This repo does not run cert-manager, so `operator/kustomization.yaml`:

1. Uses `config/crd/bases/*.yaml` directly, not `config/crd` (that adds
   `conversion.strategy: Webhook` to `clustertunnels` and cert-manager CA
   injection).
2. Uses `config/rbac`, `config/manager` and `config/default/metrics_service.yaml`,
   not `config/default` (that adds `../webhook`, `../certmanager` and
   `manager_webhook_patch.yaml`, which mounts `webhook-server-cert` and
   crash-loops the manager without cert-manager).
3. Sets `ENABLE_WEBHOOKS=false` on the manager (`cmd/main.go`).
4. Pins the image to `ghcr.io/adyanth/cloudflare-operator:0.14.0`
   (digest `sha256:0550508c64096793e692189dcd7b05842f189d6ad179026359ce0a7409689582`
   on 2026-11-17). Docker Hub stops at `0.13.1`; upstream ships the
   `controller:latest` placeholder.
5. Drops upstream's `Namespace`: Terraform owns `cloudflare-operator-system`
   (`terraform/cloudflare.tf`) so it can write `Secret/cloudflare-secrets`
   before Argo syncs. The app sets `createNamespace: "false"`.
6. Keeps the metrics endpoint like upstream (`--metrics-bind-address=:8443`).

Effect: `ClusterTunnel` / `Tunnel` can only be read or written as
`v1alpha2`; `TunnelBinding` only exists as `v1alpha1` at this tag.

Upgrade checklist: diff upstream `config/default`, `config/crd`,
`config/manager` and `cmd/main.go` (`ENABLE_WEBHOOKS`, flag defaults) between
tags; bump every `v0.14.0` ref and the image tag together; run
`kubectl kustomize argocd/platform/cloudflare-operator | grep -i webhook`
(only the `ENABLE_WEBHOOKS` env should match); verify on k3d.
