# Bootstrap age private key for sops-secrets-operator (ADR-003)

Chicken-egg: the operator cannot decrypt Git `SopsSecret` CRs until an **age
private key** exists in-cluster. That key must **never** be committed to Git.

Per [ADR-003](decisions/ADR-003-two-command-platform-bootstrap.md), the SOPS
operator and `sops-age-key-file` are provisioned by **`terraform apply`**
(platform bootstrap). The kubectl path below is a **recovery / escape hatch**
when Terraform is unavailable or the Secret was deleted.

## Prerequisites

- Same age identity already used for tfvars (see `.sops.yaml` recipients).
- Local private key file, typically `~/.config/sops/age/keys.txt` (or
  `SOPS_AGE_KEY` / `SOPS_AGE_KEY_FILE`).
- Namespace `sops` (created by the Terraform Helm release /
  `create_namespace`).

## Preferred: Terraform

Enable the sops-secrets-operator Terraform resources and supply age key
material via env / local path / SOPS-decrypted tfvars (never plaintext Git).
The age private key will reside in **Terraform state** — same class of risk as
other seeded Secrets; keep an offline backup of the age identity.

Do **not** also enable `platform-sops-secrets-operator` in
`argocd/config/features.yaml` while Terraform owns the chart (dual ownership).

## Escape hatch: kubectl one-shot

```bash
kubectl create namespace sops --dry-run=client -o yaml | kubectl apply -f -

# Secret key name MUST be `key` (matches operator mount path)
kubectl -n sops create secret generic sops-age-key-file \
  --from-file=key="$HOME/.config/sops/age/keys.txt" \
  --dry-run=client -o yaml | kubectl apply -f -
```

Never put the private key in `*.tf` source or Git.

## Recovery / rotation

- Keep an offline backup of the age private key (password manager / sealed
  offline store). Losing it loses decrypt for all encrypted CRs.
- Rotate by creating a new age identity, re-encrypting CRs to the new
  recipient, updating the Secret, then removing the old key from the Secret.

## Phase order (do not skip)

1. Secret `sops-age-key-file` exists (via Terraform apply)
2. Operator Helm Running (same apply)
3. Encrypted `SopsSecret` in Git → Argo CD
4. Native Secret materializes
5. Apps use `secretKeyRef` / `envFrom`
6. Remove TF-inlined passwords (Atuin first)
