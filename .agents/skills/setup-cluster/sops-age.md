# SOPS + age path

Terraform root: `examples/complete` (see its
[README](../../../examples/complete/README.md)). Terraform inputs live in
`examples/complete/secrets.enc.yaml`, encrypted to the human's age key in
`~/.config/sops/age/keys.txt`.

## Store setup

```bash
mkdir -p ~/.config/sops/age
[ -f ~/.config/sops/age/keys.txt ] || mise exec -- age-keygen -o ~/.config/sops/age/keys.txt
export AGE_RECIPIENT="$(mise exec -- age-keygen -y ~/.config/sops/age/keys.txt)"
```

Key env for steps 4–6. Put this line at the top of every command, because
shell state may not carry over between your commands:
`export AGE_RECIPIENT="$(mise exec -- age-keygen -y ~/.config/sops/age/keys.txt)"`.

Tell the human now: back up `keys.txt` to a password manager or offline
storage. It is the only copy, and losing it loses every secret. Never commit
it.

Root for SKILL.md steps 4 and 6: `examples/complete`.

## Terraform inputs

Run this after SKILL.md step 4, because `.sops.yaml` must already name your
key.

1. **Secrets file.** Run `mise exec -- sops -d examples/complete/secrets.enc.yaml >/dev/null`.
   If it succeeds, the file is already yours: keep it and go to item 2.
   Otherwise replace it with the skeleton:
   ```bash
   f=examples/complete/secrets.enc.yaml
   cp .agents/skills/setup-cluster/secrets.template.yaml "$f"
   mise exec -- sops -e -i "$f"
   sops_put() { V="$(cat)" mise exec -- yq -n -o json 'strenv(V)' | mise exec -- sops set --value-stdin "$f" "$1"; }
   grep '^AGE-SECRET-KEY-' ~/.config/sops/age/keys.txt | sops_put '["sops_operator"]["age_private_key"]'
   uuid="$(cat /proc/sys/kernel/random/uuid 2>/dev/null || mise exec -- uuidgen)" &&
   echo "$uuid" | sops_put '["pocket_id"]["api_token"]'
   bash .agents/skills/setup-cluster/tailnet-name.sh | sops_put '["tailscale"]["network_name"]'
   ```
   The skeleton has every key that `main.tf` reads without a default. Empty
   strings keep Coder and Cursor agents inert. The empty Argo CD backup keys
   still break the `aws` provider (SKILL.md step 7). The
   `verdaccio.htpasswd` placeholder matches no password, so Verdaccio login
   stays off until the human puts in a real `htpasswd -nbB` line.
2. **The human fills the rest** in their own terminal:
   `mise exec -- sops examples/complete/secrets.enc.yaml`. They replace
   `CHANGE_ME` in `tailscale.oauth_client_id` and
   `tailscale.oauth_client_secret`. For a private repo they also put the PAT
   from prerequisites.md into `argocd.github_token`; a public repo leaves it
   empty.

   Check: `mise exec -- sops -d examples/complete/secrets.enc.yaml | mise exec -- yq '[.. | select(. == "CHANGE_ME")] | length'`
   prints `0`.

3. **Check the saved OAuth credentials.** From the repo root, after the human
   saves both fields, run:
   ```bash
   (
     set -o pipefail
     mise exec -- sops -d examples/complete/secrets.enc.yaml \
       | mise exec -- yq -r '[.tailscale.oauth_client_id, .tailscale.oauth_client_secret] | .[]' \
       | bash .agents/skills/setup-cluster/check-tailscale-oauth.sh
   )
   ```
   Expect `Tailscale OAuth OK` ([what it checks](prerequisites.md#check-the-oauth-pair)).

## Provision command (SKILL.md step 7)

Coder needs a GitHub App (`coder.github_app.*`), so keep it off for the first
run. Argo CD's `platform-coder` then stays unhealthy, but provision waits
only for Pocket ID. Backstage needs `argocd.github_token`, so it is off too
while that is empty (public repo); drop `TF_VAR_backstage_enabled=false` once
it holds a PAT. `AWS_*`: see SKILL.md step 7.

```bash
AWS_ACCESS_KEY_ID=unused AWS_SECRET_ACCESS_KEY=unused AWS_EC2_METADATA_DISABLED=true \
  TF_VAR_coder_enabled=false TF_VAR_backstage_enabled=false mise exec -- just provision
```
