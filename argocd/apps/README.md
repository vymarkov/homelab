# App sources

Referenced by `argocd/config/features.yaml`.

- **directory** apps: YAML under `argocd/<path>/`
- **helm** apps: `values.yaml` here; chart coords in `features.yaml`

Helm apps stay `enabled: "false"` until values are filled from Terraform
(non-secret bits only; secrets remain TF-managed Secrets) and
`argocd app diff` shows no prune of live releases.

See ADR-002 / ApplicationSet `templatePatch`.
