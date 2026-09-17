# sops-secrets-operator

In-cluster SOPS + age (ADR-005). ApplicationSet entry: `platform-sops-secrets-operator`.

1. Seed age private key Secret (see [docs/sops-age-key-bootstrap.md](../../../docs/sops-age-key-bootstrap.md)).
2. Flip `enabled: "true"` in `argocd/config/features.yaml`.
3. Confirm operator Running + CRD `sopssecrets.isindir.github.com`.
4. Later (Phase D): encrypted `SopsSecret` CRs + Atuin `secretKeyRef`.

Pinned: chart **0.22.0** (k8s 1.33 matrix). Re-verify upstream matrix before bumping.
