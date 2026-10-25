# Backstage app (ADR-018)

Minimal Backstage for k8s-homelab: catalog, Pocket ID OIDC sign-in and the
app shell. Scaffolded with `@backstage/create-app` 0.9.3 (Backstage 1.56.0),
then cut down as described in
`docs/superpowers/specs/2026-10-21-backstage-design.md` §4.1.

Image: `ghcr.io/vymarkov/backstage:sha-<7>`, built by
`.github/workflows/backstage-image.yml` (pushed only from `master`).

```sh
yarn install --immutable
yarn tsc
yarn build:backend
```

Local image + k3d import: `just backstage-image` and
`just backstage-k3d-import` from the repo root.

Render the Argo Helm values against chart 2.10.2 with
`just backstage-helm-template`. Do **not** run
`helm template … backstage --repo …` from the repo root: Helm treats the
local `backstage/` app directory as the chart and fails with
`Chart.yaml file is missing`. Pull the chart to a temp dir (or use the
just recipe) instead.

Upgrades: `yarn backstage-cli versions:bump`, then rebuild.
