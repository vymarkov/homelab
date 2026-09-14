# App sources & stubs

Workload / placeholder paths referenced by `argocd/config/features.yaml`.

**Enable/disable** apps in Git via [`../config/features.yaml`](../config/features.yaml)
(`enabled: "true"|"false"`). Use field **`sourcePath`** (not `path`) for the
manifest directory — the git-files generator reserves `path` for its own metadata.

The ApplicationSet [`../bootstrap/applicationset.yaml`](../bootstrap/applicationset.yaml)
creates Application CRs only for enabled entries. Conditional `automated` sync
is applied via `templatePatch` (not inline go-template inside `template.spec`).

See [ADR-002](../../docs/decisions/ADR-002-argocd-gitops-minimal-terraform.md).

## Toggle semantics

| Change | Effect |
| --- | --- |
| `enabled: "true"` | ApplicationSet creates/keeps the Application |
| `enabled: "false"` | Application CR removed; **resources preserved** (`preserveResourcesOnDeletion`) |
| Full uninstall (e.g. Longhorn) | Separate step: TF `longhorn_enabled=false` / Helm uninstall after PVC migration — do not rely on disable alone |

## Stubs

`stubs/<app>/` hold safe placeholder ConfigMaps until Helm values move out of Terraform.
