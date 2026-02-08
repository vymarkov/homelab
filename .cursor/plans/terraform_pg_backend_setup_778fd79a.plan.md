---
name: Terraform pg backend setup
overview: Configure the Terraform pg backend to use the existing Neon PostgreSQL database for remote state, using environment variables for the connection string and migrating existing local state.
todos: []
isProject: false
---

# Terraform PostgreSQL backend setup

## Current state

- **Neon PostgreSQL** is already set up (TODO line 1 done) and will be used as the [Terraform pg backend](https://developer.hashicorp.com/terraform/language/settings/backends/pg).
- **No backend** is configured: [terraform/providers.tf](terraform/providers.tf) only has `terraform { required_providers { ... } }` and no `backend` block. Backend config will live in a dedicated file.
- **Local state exists**: `terraform/terraform.tfstate` (and backups) are present, so the plan must migrate this state to the remote backend.
- **Secrets pattern**: Sensitive values live in sops-encrypted [terraform/terraform.enc.tfvars](terraform/terraform.enc.tfvars) and/or local `.env` (gitignored). Backend credentials should not go in `.tf` or committed files; use env vars only.

## Backend behavior (pg)

- Stores state in a single table in a Postgres schema (default schema name: `terraform_remote`).
- Creates the schema and table on first `terraform init` if they do not exist.
- Uses advisory locks for state locking.
- Connection is via `conn_str` (PostgreSQL URL) or libpq env vars; HashiCorp recommends **environment variables** so credentials are not written to disk.

## Implementation steps

### 1. Add the pg backend block

Create a new file [terraform/backend.tf](terraform/backend.tf) that holds only the backend configuration. Terraform merges all `.tf` files, so the `terraform { backend "pg" {} }` block can live in its own file; keep `required_providers` in [terraform/providers.tf](terraform/providers.tf) unchanged. Use **no** `conn_str` in code so credentials stay out of version control:

**terraform/backend.tf:**

```hcl
terraform {
  backend "pg" {}
}
```

Optional: if you want a specific schema name (e.g. `terraform_state`), add `schema_name = "terraform_state"` inside `backend "pg" { }`. Otherwise the default `terraform_remote` is used.

### 2. Document and supply the connection string via env

- **Add to [.env.example**](.env.example) a placeholder so others know what to set:
  - `PG_CONN_STR=postgres://user:password@host/dbname?sslmode=require`
  - For Neon, the URL is typically: `postgres://USER:PASSWORD@ep-XXX-YYY.region.aws.neon.tech/neondb?sslmode=require` (from Neon dashboard → connection string).
- **Keep the real value only in `.env**` (already in [.gitignore](.gitignore)); do not commit it.
- Ensure `PG_CONN_STR` is exported before running Terraform (e.g. `direnv`/devbox already loads `.env` in this repo; if not, `export PG_CONN_STR=...` or use a small wrapper script).

Do **not** put `conn_str` in `terraform.enc.tfvars` or in the backend block: backend config is not variable-interpolated and would end up in plan files and `.terraform/`.

### 3. Ensure the Neon database exists

Per TODO, Neon is already set up. Confirm that:

- The Neon project has a database (e.g. default `neondb` or a dedicated one like `terraform_backend`).
- The connection string uses that database name and has credentials with permission to create schema/table (Neon’s default user is sufficient).

No Terraform or code change required if this is already done.

### 4. Initialize backend and migrate state

From the **terraform** directory, with `PG_CONN_STR` set:

```bash
cd terraform
terraform init -reconfigure
```

Terraform will prompt to migrate existing state from local to the pg backend. Choose **yes** so the current `terraform.tfstate` is copied to Postgres. After a successful migration, local `terraform.tfstate` is no longer used; you can remove or archive the local state and backup files if desired (optional, and only after verifying `terraform plan` works against the remote backend).

If you ever need to re-init without migrating (e.g. new clone): run `terraform init -reconfigure` with `PG_CONN_STR` set; no migration prompt if there is no local state.

### 5. Verify and clean up (optional)

- Run `terraform plan` and confirm it runs against the remote state (no errors, expected plan output).
- Optionally add a one-line note in [terraform/NOTES.md](terraform/NOTES.md) or README that the pg backend is used and requires `PG_CONN_STR` (or doc link) so future contributors know.

## Flow summary

```mermaid
sequenceDiagram
  participant Dev
  participant Env
  participant Terraform
  participant NeonPG

  Dev->>Env: Set PG_CONN_STR in .env
  Dev->>Terraform: terraform init -reconfigure
  Terraform->>Env: Read PG_CONN_STR
  Terraform->>NeonPG: Connect, create schema/table if needed
  Terraform->>Dev: Prompt: migrate state?
  Dev->>Terraform: Yes
  Terraform->>NeonPG: Write state to pg backend
  Terraform->>Dev: Init complete
```



## Security notes

- **No `conn_str` in repo**: Backend block stays empty; credentials only in `PG_CONN_STR` (or other libpq env vars).
- **No `-backend-config` file with secrets**: Using `-backend-config=conn_str=...` would store the secret in `.terraform/` and in plan files; avoid for production.
- **Neon**: Use `sslmode=require` in the connection string (Neon requires TLS).

## Rollback

If you need to revert to local state later: in [terraform/backend.tf](terraform/backend.tf) change `backend "pg" {}` to `backend "local" {}` (or remove the file and the backend block for default local), run `terraform init -reconfigure`, and restore state from backup if you had removed local state files.