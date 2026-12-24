# Secrets Management with SOPS and age

This project uses [SOPS](https://github.com/getsops/sops) with [age](https://github.com/FiloSottile/age) encryption to manage sensitive values in `terraform.tfvars`.

## Create your own secrets (Kubernetes apps)

The repo ships **templates** (`argocd/**/sopssecret-*.yaml.example`) and no
secrets of its own. You bring your own age key; `just secrets-init` turns the
templates into encrypted `SopsSecret` files that Argo CD syncs and the
sops-secrets-operator decrypts (ADR-005, ADR-034 phase 3). ADR-052 adds an
optional ESO path. `examples/complete` uses that path with dummy
`SopsSecret` files in `examples/complete/secrets/` and a separate local age
key (`just dummy-secrets-init`).

> The `.yaml.example` extension is deliberate: Argo applies every `*.yaml`
> in a synced directory, so a `*.example.yaml` would be applied with placeholders.

### 1. Create your age key

```bash
mkdir -p ~/.config/sops/age
age-keygen -o ~/.config/sops/age/keys.txt
```

Keep `keys.txt` private and back it up; never commit it. The cluster needs the
same private key: Terraform seeds it as Secret `sops-age-key-file` from
`sops_age_private_key` (see [sops-age-key-bootstrap.md](sops-age-key-bootstrap.md)).

### 2. Generate the encrypted secrets

```bash
mise exec -- just secrets-init
```

It prints one `created <file>` line per secret and a count, never a value. The
recipient is `AGE_RECIPIENT` if set, otherwise derived from
`~/.config/sops/age/keys.txt`. For every `sopssecret-X.yaml.example` it writes
`sopssecret-X.enc.yaml` next to it (random passwords and tokens, encrypted with
your key) and creates `.sops.yaml` if you have none. An **existing `*.enc.yaml`
is never overwritten**: a new password would no longer match the live
PostgreSQL role (ADR-005). Do not delete a single `*.enc.yaml` and re-run:
its partner file (role Secret vs. connection URI) would no longer match.
Commit the generated files to **your** repository only.

### 3. Values that cannot be generated

`SMTP_PASSWORD` (OneTimeSecret) is yours to supply; unset means empty:

```bash
SMTP_PASSWORD='your-smtp-password' mise exec -- just secrets-init
```

### 4. Use an external database for one app

The database URI is the only place an app's database is configured (hard rule
in [AGENTS.md](../AGENTS.md#app-secrets-database-uris-reloader-hard-rules)), so
one app can move to AWS RDS, Google Cloud SQL or another cluster by changing
that URI only. Pass it when generating:

```bash
ATUIN_DATABASE_URI='postgresql://user:pass@db.example.com:5432/atuin?sslmode=require' \
  mise exec -- just secrets-init
```

Variables: `ATUIN_DATABASE_URI`, `POCKETID_DATABASE_URI`, `CODER_DATABASE_URI`,
`BACKSTAGE_DATABASE_URI`, `ONETIMESECRET_DATABASE_URI`
(`ONETIMESECRET_DATABASE_URI_MIGRATIONS` defaults to it), `VAULTWARDEN_DATABASE_URI`,
`LITELLM_DATABASE_URI`. The value is written
verbatim (URL-encode special characters in the password yourself). Backstage
creates one database per plugin (`backstage_plugin_<id>`), so its URI user needs
`CREATEDB` or those databases must exist. The in-cluster CNPG role and database
for that app stay unused; removing them is separate Git work.

### 5. Change a secret later

`just secrets-init` never overwrites an existing file. Edit the encrypted file
in place with `sops <file>`; Argo syncs it and Reloader restarts the app
(workloads annotated per ADR-015). Password rotation, the role/URI pair and the
complete Reloader list are the
[`changing-app-secrets`](../.agents/skills/changing-app-secrets/SKILL.md)
skill.

### 6. Add your own secret

Templates are [gomplate](https://docs.gomplate.ca/) (Go template) files; keep
the `SopsSecret` shape and put one of these helpers in every `stringData`
value:

| Helper | Meaning |
| --- | --- |
| `{{ template "password" "<id>" }}` | random hex password (24 bytes), the same for every use of `<id>` in one run |
| `{{ template "secret" "<id>" }}` | random base64 token (32 bytes) |
| `{{ template "hexsecret" "<id>" }}` | random token, 32 bytes as hex |
| `{{ template "user" "<NAME>" }}` | value of environment variable `NAME`, else empty |

Quote the value (`'...'`) so the file stays valid YAML. To embed a password in a
URI, or to let `<APP>_DATABASE_URI` replace the whole URI, see
`argocd/apps/atuin/secrets/sopssecret-atuin-db.yaml.example`. The helpers live
in `scripts/secrets-init.lib.tmpl`; every value derives from one random seed per
run that is never stored.

`scripts/check-secret-templates.sh` (CI) renders each template and rejects
unknown helpers, invalid YAML and hard-coded values.

### 7. Safety

- `*.enc.yaml` files are encrypted to **your** key; they never go into the
  public repo (ADR-034). `*.yaml.example` files are safe to publish.
- If your age key leaks: generate a new key, move the old `*.enc.yaml` aside,
  run `just secrets-init` with the new key, then change the database role
  passwords to the new values (PostgreSQL does not follow Git).

### Secret contract

| Secret (namespace) | Keys | Application |
| --- | --- | --- |
| `atuin-db` (`atuin`) | `ATUIN_DB_URI` | `app-atuin` |
| `pocket-id-db` (`pocket-id`) | `DB_CONNECTION_STRING` | `platform-pocket-id` |
| `pocket-id-encryption` (`pocket-id`) | `ENCRYPTION_KEY` | `platform-pocket-id` |
| `coder-db-url` (`coder`) | `url` | `platform-coder` |
| `backstage-env` (`platform-apps`) | `POSTGRES_URL`, `POSTGRES_PASSWORD` (dropped after the image bump), `AUTH_SESSION_SECRET` | `app-backstage` |
| `onetimesecret` (`platform-apps`) | `SECRET`, `SECRET_PREVIOUS`, `AUTH_SECRET`, `ARGON2_SECRET`, `ACCOUNT_ID_SECRET`, `VALKEY_PASSWORD`, `VALKEY_URL`, `valkey.conf`, `AUTH_DATABASE_URL`, `AUTH_DATABASE_URL_MIGRATIONS`, `SMTP_PASSWORD` | `app-onetimesecret` |
| `onetimesecret-cookie` (`platform-apps`) | `cookie_secret` (oauth2-proxy session cookie; ADR-037) | `app-onetimesecret` |
| `homepage-auth` (`homepage`) | `HOMEPAGE_AUTH_SECRET` | `app-homepage` |
| `vaultwarden-db` (`vaultwarden`) | `DATABASE_URL` | `app-vaultwarden` (ADR-041) |
| `forgejo-db` (`platform-apps`) | `DATABASE_URL` | `app-forgejo` (ADR-043) |
| `forgejo-admin` (`platform-apps`) | `username`, `password` (local break-glass admin) | `app-forgejo` (ADR-043) |
| `litellm` (`platform-apps`) | `LITELLM_MASTER_KEY`, `DATABASE_URL`, `UI_PASSWORD`, `TAILSCALE_MCP_BEARER_TOKEN`, `ARGOCD_MCP_INBOUND_TOKEN`, `GROQ_API_KEY`, `CLOUDFLARE_API_KEY`, `CLOUDFLARE_ACCOUNT_ID`, `GEMINI_API_KEY`, `OPENROUTER_API_KEY`, `ZAI_API_KEY`, `ENTRIM_API_KEY`, `TAILSCALE_API_KEY`, `ARGOCD_API_TOKEN`, `PROXY_ADMIN_ID` (set from `LITELLM_PROXY_ADMIN_ID` at render; the provider and Argo keys come from the env vars of the same name) | `app-litellm` (ADR-047) |
| `postgresql-{atuin,pocketid,coder,backstage,onetimesecret,vaultwarden,forgejo,litellm}-role` (`postgresql`) | `username`, `password` (CNPG basic-auth) | `*-database` Applications |
| `postgresql-app`, `postgresql-superuser` (`postgresql`) | `username`, `password` | CNPG cluster |

The app Secrets sync inside the app's own Application (`secretsPath` in
`argocd/config/features.yaml`); the `postgresql-*` Secrets live with the
database Applications.

One exception: `app-homepage` is a `directory` app, and `secretsPath` only
applies to `helm` rows. Render `argocd/apps/homepage/sopssecret-homepage-auth.yaml.example`
with `just secrets-init`, then list the generated
`sopssecret-homepage-auth.enc.yaml` in `argocd/apps/homepage/kustomization.yaml`
resources (or in your own overlay). The file is not listed by default because
this repository ships templates only.

## Local Setup

1. **Install SOPS and age:**
   ```bash
   # Using mise (recommended)
   mise install
   eval "$(mise activate bash)"

   # Or via nix-shell
   nix-shell -p sops age

   # Or via Homebrew (macOS)
   brew install sops age
   ```

2. **Generate an age key (first-time setup):**
   ```bash
   mkdir -p ~/.config/sops/age
   age-keygen -o ~/.config/sops/age/keys.txt
   ```
   Save the public key displayed - you'll need it for `.sops.yaml`.

3. **Decrypt secrets for local development:**
   ```bash
   # Decrypt with sops directly (the helper script was removed in #124)
   sops -d terraform.tfvars.enc > terraform.tfvars
   ```

4. **Edit encrypted secrets:**
   ```bash
   sops terraform.tfvars.enc
   ```

## GitHub Actions Setup

To use SOPS in GitHub Actions workflows:

1. **Store the age private key as a GitHub secret:**
   - Go to your repository → Settings → Secrets and variables → Actions
   - Create a new secret named `SOPS_AGE_KEY`
   - Paste the contents of `~/.config/sops/age/keys.txt` (the full file including the comment and private key)

2. **Add SOPS decryption to your workflow:**
   ```yaml
   name: Terraform

   on:
     push:
       branches: [master]
     pull_request:
       branches: [master]

   jobs:
     terraform:
       runs-on: ubuntu-latest
       
       steps:
         - name: Checkout
           uses: actions/checkout@v4

         - name: Install tools
           uses: jdx/mise-action@138657d3802327733c2c415677eb495ff96a46ca # v5.6.0
           with:
             version: 2026.12.6

         - name: Decrypt secrets
           env:
             SOPS_AGE_KEY: ${{ secrets.SOPS_AGE_KEY }}
           run: |
             mise exec -- sops -d terraform/terraform.tfvars.enc > terraform/terraform.tfvars

         - name: Terraform Init
           run: mise exec -- terraform -chdir=<deployment-root> init

         - name: Terraform Plan
           run: mise exec -- terraform -chdir=<deployment-root> plan
   ```

3. **Alternative: Use the SOPS GitHub Action:**
   ```yaml
   - name: Decrypt secrets
     uses: mozilla/sops-action@v1
     with:
       age-secret-key: ${{ secrets.SOPS_AGE_KEY }}
       file: terraform/terraform.tfvars.enc
       output-file: terraform/terraform.tfvars
   ```

## .sops.yaml Configuration

Create a `.sops.yaml` file in the repository root:

```yaml
creation_rules:
  - path_regex: terraform/terraform\.tfvars\.enc$
    age: >-
      age1xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx
```

Replace the `age1...` public key with your actual age public key.

## Security Notes

- **Never commit** the decrypted `terraform.tfvars` file
- Add `terraform/terraform.tfvars` to `.gitignore`
- The encrypted file `terraform.tfvars.enc` is safe to commit
- Rotate the age key periodically and update GitHub secrets accordingly
