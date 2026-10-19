# Log in to Argo CD with the CLI

Local user is `admin`. The password is the Terraform output `argocd_admin_password`.
`cursor-mcp` is an API-token account and cannot be used for `argocd login`.

The CLI talks to the Tailscale Ingress, which terminates TLS and does not
pass native gRPC. Use `--grpc-web`. Do not use `--plaintext`.

## Host

`https://argocd<suffix>.<tailnet>.ts.net`

`suffix` is empty when `env` is `prod`, otherwise `-${env}` (sandbox →
`argocd-sandbox.<tailnet>.ts.net`). `<tailnet>` is `tailnet_network_name`.

## examples/complete

After step 1 apply (`argocd_enabled` and `argocd_ui_enabled`):

```bash
devbox run -- terraform -chdir=examples/complete output -raw argocd_admin_password

devbox run -- argocd login argocd-sandbox.<tailnet>.ts.net \
  --grpc-web \
  --username admin
```

Paste the password at the prompt. `--password` works if you accept it in
shell history.

## Production root

`terraform/` is its own root, so the output name is the same and the host
has no suffix when `env` is `prod`:

```bash
devbox run -- terraform -chdir=terraform output -raw argocd_admin_password

devbox run -- argocd login argocd.<tailnet>.ts.net --grpc-web --username admin
```

Check the session with `argocd account get-user-info`.
Minting an API token after this login is in
[argocd-mcp-cursor.md](argocd-mcp-cursor.md).
