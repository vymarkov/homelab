# sops-secrets-operator

In-cluster SOPS + age ([ADR-003](../../../docs/decisions/ADR-003-two-command-platform-bootstrap.md)).
**Deployed by Terraform** (`terraform/sops-secrets-operator.tf`), not Argo CD.
ApplicationSet entry `platform-sops-secrets-operator` must stay `enabled: "false"`.

1. Set `sops_secrets_operator_enabled = true` and `sops_age_private_key` (see
   [docs/sops-age-key-bootstrap.md](../../../docs/sops-age-key-bootstrap.md)).
2. `terraform apply` → namespace, Secret, Helm chart **0.22.0**.
3. Confirm operator Running + CRD `sopssecrets.isindir.github.com`.
4. Later: encrypted `SopsSecret` CRs in Git (Argo) + app `secretKeyRef`.

Values here are a reference / future escape hatch only.
