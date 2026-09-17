# sops-secrets-operator

In-cluster SOPS + age ([ADR-003](../../../docs/decisions/ADR-003-two-command-platform-bootstrap.md)).
**Deployed by Terraform**, not Argo CD. ApplicationSet entry
`platform-sops-secrets-operator` must stay `enabled: "false"`.

1. Platform: `terraform apply` creates the Helm release + Secret `sops-age-key-file`
   (see [docs/sops-age-key-bootstrap.md](../../../docs/sops-age-key-bootstrap.md)).
2. Confirm operator Running + CRD `sopssecrets.isindir.github.com`.
3. Later: encrypted `SopsSecret` CRs in Git (Argo) + app `secretKeyRef`.

Pinned: chart **0.22.0** (k8s 1.33 matrix). Re-verify upstream matrix before bumping.
Values here are a reference / future escape hatch only.
