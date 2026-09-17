# Application ownership

Owned by ApplicationSet-generated Application **`app-argocd-backup`**
(`argocd/config/features.yaml` → `sourcePath: argocd/argocd-backup`).

Do not put an `Application` CR in this directory (dual-ownership with the
ApplicationSet child). Bootstrap via `argocd/root-app.yaml` only.
