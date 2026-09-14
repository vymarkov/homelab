# Bootstrap age private key for sops-secrets-operator (ADR-005)

Chicken-egg: the operator cannot decrypt Git `SopsSecret` CRs until an **age
private key** exists in-cluster. That key must **never** be committed to Git.

## Prerequisites

- Same age identity already used for tfvars (see `.sops.yaml` recipients).
- Local private key file, typically `~/.config/sops/age/keys.txt` (or
  `SOPS_AGE_KEY` / `SOPS_AGE_KEY_FILE`).
- Namespace `sops` (created by the Helm chart / `CreateNamespace=true`).

## One-shot (preferred for first install)

```bash
# Ensure namespace exists (or let Argo create it on first sync after enable)
kubectl create namespace sops --dry-run=client -o yaml | kubectl apply -f -

# Secret key name MUST be `key` (matches values.yaml mount path)
kubectl -n sops create secret generic sops-age-key-file \
  --from-file=key="$HOME/.config/sops/age/keys.txt" \
  --dry-run=client -o yaml | kubectl apply -f -
```

Then set `platform-sops-secrets-operator` `enabled: "true"` in
`argocd/config/features.yaml` and sync.

## Recovery / rotation

- Keep an offline backup of the age private key (password manager / sealed
  offline store). Losing it loses decrypt for all encrypted CRs.
- Rotate by creating a new age identity, re-encrypting CRs to the new
  recipient, updating the Secret, then removing the old key from the Secret.

## What Terraform may do later

A short-lived TF `kubernetes_secret_v1` that reads the key from a local path
or env is acceptable for DR, but it puts the key in **Terraform state** —
prefer the kubectl one-shot unless you accept that tradeoff. Never put the
private key in `*.tf` or Git.

## Phase order (do not skip)

1. This Secret exists
2. Operator Helm enabled / Running
3. Encrypted `SopsSecret` in Git
4. Native Secret materializes
5. Apps use `secretKeyRef` / `envFrom`
6. Remove TF-inlined passwords (Atuin first)
