# 1Password path

Terraform root: `examples/onepassword` (see its
[README](../../../examples/onepassword/README.md)). Terraform reads its inputs
from item `terraform` in vault `homelab-vault` through a read-only service
account. The age private key for in-cluster SopsSecrets sits in the same
item, so no file you edit holds a secret. Terraform state
(`examples/onepassword/terraform.tfstate`, gitignored) still stores them in
plaintext, as on every path.

## Store setup

1. **Sign in.** The workspace cannot reach the 1Password app on the host, so
   `op whoami` fails there unless `op` is already signed in. If it fails, offer
   SOPS + age (SKILL.md step 2); do not send the human to the app settings.
2. **Vault.** `op vault get homelab-vault >/dev/null 2>&1 || op vault create homelab-vault`
3. **Item.** The age key, Pocket ID token and tailnet name are filled in for
   the human. The Tailscale fields start as `CHANGE_ME`. There is no
   `argocd_github_token` field: a public repo needs none. If an existing
   `~/.config/sops/age/keys.txt` already decrypts the repo's `*.enc.yaml`,
   set `AGE_KEY="$(grep '^AGE-SECRET-KEY-' ~/.config/sops/age/keys.txt)"`
   instead of generating a new key.
   ```bash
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
4. **Key env for steps 4–6.** Put these lines at the top of every command,
   because shell state may not carry over between your commands:
   ```bash
   key_ref=op://homelab-vault/terraform/terraform/sops_age_private_key
   export AGE_RECIPIENT="$(op read "$key_ref" | mise exec -- age-keygen -y)"
   export SOPS_AGE_KEY="$(op read "$key_ref")"   # for sops -d / sops edits
   ```

Root for SKILL.md steps 4 and 6: `examples/onepassword`.

## Terraform inputs

1. **The human fills the fields** in the 1Password app: vault
   `homelab-vault` → item `terraform` → Edit:
   - `tailscale_oauth_client_id`, `tailscale_oauth_client_secret`: replace
     `CHANGE_ME` with the OAuth client from prerequisites.md
   - private repo only: add a password field labelled `argocd_github_token`
     to the `terraform` section, holding the PAT from prerequisites.md.
     `main.tf` reads it with `try()`, so a public repo leaves it out:
     Terraform then creates no repo Secret and Argo CD clones anonymously.

   Check without printing the values:
   ```bash
   fields="tailscale_oauth_client_id tailscale_oauth_client_secret"   # private repo: add argocd_github_token
   for f in $fields; do
     v="$(op read "op://homelab-vault/terraform/terraform/$f")" && [[ -n "$v" && "$v" != CHANGE_ME ]] && echo "ok $f" || echo "MISSING $f"
   done
   ```

   Check the saved OAuth pair from the repo root:
   ```bash
   (
     set -o pipefail
     ref=op://homelab-vault/terraform/terraform
     { op read "$ref/tailscale_oauth_client_id" && op read "$ref/tailscale_oauth_client_secret"; } \
       | bash .agents/skills/setup-cluster/check-tailscale-oauth.sh
   )
   ```
   Expect `Tailscale OAuth OK` ([what it checks](prerequisites.md#check-the-oauth-pair)).
2. **Service account.** It gets read-only access to this vault, and its
   token is stored in the vault, never shown:
   ```bash
   SA_TOKEN="$(op service-account create k8s-homelab-terraform --vault homelab-vault:read_items --raw)" && export SA_TOKEN &&
   mise exec -- yq -n -o json '.title = "terraform-service-account" | .category = "PASSWORD" |
     .fields = [{"id": "password", "label": "password", "type": "CONCEALED", "purpose": "PASSWORD", "value": strenv(SA_TOKEN)}]' \
   | op item create --vault homelab-vault - >/dev/null
   unset SA_TOKEN
   ```
   If creation is refused (the plan or role does not allow it), tell the
   human and offer SOPS + age.

   Check: `OP_SERVICE_ACCOUNT_TOKEN="$(op read op://homelab-vault/terraform-service-account/password)" op vault list`
   lists only `homelab-vault`.

## Provision command (SKILL.md step 7)

`AWS_*`: see SKILL.md step 7.

```bash
AWS_ACCESS_KEY_ID=unused AWS_SECRET_ACCESS_KEY=unused AWS_EC2_METADATA_DISABLED=true \
OP_SERVICE_ACCOUNT_TOKEN="$(op read op://homelab-vault/terraform-service-account/password)" \
  mise exec -- just --justfile examples/onepassword/justfile provision
```
