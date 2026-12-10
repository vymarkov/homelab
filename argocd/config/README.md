# GitOps config

- `features.yaml` — base toggles for ApplicationSet (schema, chart pins, paths).
  Global unless a profile overlay sets `enabled` (ADR-026).
  - `sourceKind: directory` → Git `sourcePath`
  - `sourceKind: helm` → upstream `chartRepo`/`chart` + `valuesPath`/`valueFile` from this repo
  Not a Kubernetes manifest; keep out of raw sync paths.
- `features.<profile>.yaml` — overlay entries may set `name`, `enabled`,
  and optional `valueFiles` (list of basenames under the app `valuesPath`,
  layered after the base `valueFile`; ADR-026).
  Prod and DR use `features.prod.yaml`. k3d uses `features.k3d.yaml` via
  `argocd/profiles/k3d` when `argocd_features_profile = "k3d"`.
  Break-glass `kubectl apply -f argocd/root-app.yaml` resets k3d to the prod
  profile; re-run `just provision` instead.
