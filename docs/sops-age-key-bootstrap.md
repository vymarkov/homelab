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
- Namespace `sops` (created by Terraform `kubernetes_namespace_v1.sops`).

## Preferred: Terraform

1. Set in the deployment root's encrypted tfvars (private `homelab-infra` repo):

   ```hcl
   sops_secrets_operator_enabled = true
   sops_age_private_key = <<-EOT
     AGE-SECRET-KEY-...
   EOT
   ```

   Edit safely with `sops <deployment-root>/terraform.enc.tfvars` (and DR/dev enc
   files if those roots enable the operator).

2. Or override without putting the key in tfvars:

   ```bash
   export TF_VAR_sops_age_private_key="$(cat "$HOME/.config/sops/age/keys.txt")"
   # CI: map GitHub Actions secret SOPS_AGE_KEY → TF_VAR_sops_age_private_key
   ```

3. `terraform apply` creates namespace `sops`, Secret `sops-age-key-file`
   (data key `key`), and Helm chart `sops-secrets-operator` **0.22.0**.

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

## After apply (smoke checks)

```bash
kubectl -n sops get secret sops-age-key-file
kubectl -n sops get deploy,pods
kubectl get crd sopssecrets.isindir.github.com
```

## Enable-true plan (operator)

With decrypted tfvars (or `TF_VAR_sops_age_private_key`) and
`sops_secrets_operator_enabled = true`:

```bash
devbox run -- terraform -chdir=<deployment-root> plan -out=tfplan-sops
# review plan, then: terraform -chdir=<deployment-root> apply tfplan-sops
```

Disable by setting `sops_secrets_operator_enabled = false` and reviewing the
destroy plan before apply.
