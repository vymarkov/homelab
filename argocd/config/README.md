# GitOps config

- `features.yaml` — toggles for ApplicationSet.
  - `sourceKind: directory` → Git `sourcePath`
  - `sourceKind: helm` → upstream `chartRepo`/`chart` + `valuesPath`/`valueFile` from this repo
  Not a Kubernetes manifest; keep out of raw sync paths.
