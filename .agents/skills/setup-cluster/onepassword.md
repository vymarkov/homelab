# 1Password path

Terraform root: `examples/onepassword` (see its
[README](../../../examples/onepassword/README.md)). Terraform reads its inputs
from item `terraform` in vault `homelab-vault` through a 1Password service
account. The age private key for in-cluster SopsSecrets sits in the same
item, so no file you edit in the repo holds a secret; only the service
account token sits in the workspace, in `~/.config/op/` (mode 600). Terraform state
(`examples/onepassword/terraform.tfstate`, gitignored) still stores them in
plaintext, as on every path.

## Store setup

This flow has not been run against a live 1Password account yet. If a step
fails and you cannot fix it, tell the human and offer SOPS + age (SKILL.md
step 2). The workspace cannot reach the 1Password desktop app on the host, so
`op` signs in with a service account token
([docs](https://developer.1password.com/docs/service-accounts/get-started/)).
It needs `op` 2.18.0 or later (`op --version`; install: prerequisites.md).

1. **Vault and service account.** The human does this on 1Password.com:
   - Create a new vault `homelab-vault`. Not Personal, Private, Employee or
     the default Shared vault: a service account cannot get those. Create it
     first, because a service account's vaults cannot change after creation.
   - Open Developer → Directory → Infrastructure Secrets Management → Other →
     Create a Service Account. By default only owners and administrators of a
     Teams or Business account may. If the option is missing, offer SOPS + age.
   - Name it `k8s-homelab`. Leave "can create vaults" off. Add
     `homelab-vault`, and in its settings give it the read and write item
     permissions (`read_items`, `write_items`): they cannot change later. No
     Environments.
   - Create it and copy the token (`ops_…`). It is shown once.

   The human hands the token to the workspace in their **own host terminal**,
   not in chat and not as an argument:
   ```bash
   ssh -t homelab.devpod 'umask 077; mkdir -p ~/.config/op && read -rs -p "Service account token: " t && printf "%s" "$t" >~/.config/op/sa-token && chmod 600 ~/.config/op/sa-token; unset t; echo'
   ```
   Then you check it, printing no value:
   ```bash
   f=~/.config/op/sa-token
   test -s "$f" && [ "$(stat -c %a "$f")" = 600 ] && echo "token file ok" || echo "TOKEN FILE MISSING"
   export OP_SERVICE_ACCOUNT_TOKEN="$(cat "$f")"
   op user get --me | grep -q 'Type: *SERVICE_ACCOUNT' && echo "service account ok" || echo "NOT A SERVICE ACCOUNT TOKEN"
   op vault get homelab-vault >/dev/null && echo "vault ok" || echo "NO ACCESS TO homelab-vault"
   ```
   Read the token only from that file, inside the command that needs it. Never
   print it or pass it as an argument.
2. **Item.** The age key, Pocket ID token and tailnet name are filled in for
   the human. The Tailscale fields start as `CHANGE_ME`. There is no
   `argocd_github_token` field: a public repo needs none. If an existing
   `~/.config/sops/age/keys.txt` already decrypts the repo's `*.enc.yaml`,
   set `AGE_KEY="$(grep '^AGE-SECRET-KEY-' ~/.config/sops/age/keys.txt)"`
   instead of generating a new key.
   ```bash
   export OP_SERVICE_ACCOUNT_TOKEN="$(cat ~/.config/op/sa-token)"
   export AGE_KEY="$(mise exec -- age-keygen 2>/dev/null | grep '^AGE-SECRET-KEY-')"
   export POCKETID_TOKEN="$(cat /proc/sys/kernel/random/uuid 2>/dev/null || mise exec -- uuidgen)"
   export TAILNET="$(bash .agents/skills/setup-cluster/tailnet-name.sh)"
   mise exec -- yq -n -o json '
     .title = "terraform" | .category = "LOGIN" |
     .sections = [{"id": "terraform", "label": "terraform"}] |
     .fields = [
       {"label": "tailnet_network_name",          "type": "STRING",    "value": strenv(TAILNET)},
       {"label": "tailscale_oauth_client_id",     "type": "CONCEALED", "value": "CHANGE_ME"},
       {"label": "tailscale_oauth_client_secret", "type": "CONCEALED", "value": "CHANGE_ME"},
       {"label": "pocketid_api_token",            "type": "CONCEALED", "value": strenv(POCKETID_TOKEN)},
       {"label": "sops_age_private_key",          "type": "CONCEALED", "value": strenv(AGE_KEY)}
     ] | .fields[] |= (.id = .label | .section = {"id": "terraform"})' \
   | op item create --vault homelab-vault - >/dev/null
   unset AGE_KEY POCKETID_TOKEN
   ```
   If `op` rejects the JSON, compare it with `op item template get Login`
   and adjust the JSON. Keep every field label exactly as written:
   `examples/onepassword/main.tf` looks fields up by label.
3. **Key env for steps 4–6.** Put these lines at the top of every command,
   because shell state may not carry over between your commands:
   ```bash
   export OP_SERVICE_ACCOUNT_TOKEN="$(cat ~/.config/op/sa-token)"
   key_ref=op://homelab-vault/terraform/terraform/sops_age_private_key
   export AGE_RECIPIENT="$(op read "$key_ref" | mise exec -- age-keygen -y)"
   export SOPS_AGE_KEY="$(op read "$key_ref")"   # for sops -d / sops edits
   ```

Root for SKILL.md steps 4 and 6: `examples/onepassword`.

## Terraform inputs

1. **The human fills the fields** in 1Password (web or app): vault
   `homelab-vault` → item `terraform` → Edit:
   - `tailscale_oauth_client_id`, `tailscale_oauth_client_secret`: replace
     `CHANGE_ME` with the OAuth client from prerequisites.md
   - private repo only: add a password field labelled `argocd_github_token`
     to the `terraform` section, holding the PAT from prerequisites.md.
     `main.tf` reads it with `try()`, so a public repo leaves it out:
     Terraform then creates no repo Secret and Argo CD clones anonymously.

   Check without printing the values (key env lines first):
   ```bash
   fields="tailscale_oauth_client_id tailscale_oauth_client_secret"   # private repo: add argocd_github_token
   for f in $fields; do
     v="$(op read "op://homelab-vault/terraform/terraform/$f")" && [[ -n "$v" && "$v" != CHANGE_ME ]] && echo "ok $f" || echo "MISSING $f"
   done
   ```

   Check the saved OAuth pair from the repo root (key env lines first):
   ```bash
   (
     set -o pipefail
     ref=op://homelab-vault/terraform/terraform
     { op read "$ref/tailscale_oauth_client_id" && op read "$ref/tailscale_oauth_client_secret"; } \
       | bash .agents/skills/setup-cluster/check-tailscale-oauth.sh
   )
   ```
   Expect `Tailscale OAuth OK` ([what it checks](prerequisites.md#check-the-oauth-pair)).
2. **Terraform's token.** Terraform reads this vault with the same service
   account token, so the human guards one token. It can also write. For least
   privilege the human may make a second service account with only `read_items`
   on `homelab-vault` and save its token to `~/.config/op/sa-token-tf` the same
   way as above (`sa-token-tf` instead of `sa-token`); the provision command
   below uses that file when it exists.

## Provision command (SKILL.md step 7)

`AWS_*`: see SKILL.md step 7.

The command is one single-quoted `bash -c`, so the token is read inside the
child and never lands in an argument list (`ps`). Detach it as
`setsid nohup bash -c '…' </dev/null >/tmp/run.log 2>&1 &`.

```bash
bash -c 'f=~/.config/op/sa-token-tf; [ -s "$f" ] || f=~/.config/op/sa-token
  export OP_SERVICE_ACCOUNT_TOKEN="$(cat "$f")" AWS_ACCESS_KEY_ID=unused AWS_SECRET_ACCESS_KEY=unused AWS_EC2_METADATA_DISABLED=true
  exec mise exec -- just --justfile examples/onepassword/justfile provision'
```
