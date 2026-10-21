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

Upgrades: `yarn backstage-cli versions:bump`, then rebuild.
