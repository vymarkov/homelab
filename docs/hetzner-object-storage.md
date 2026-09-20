# Hetzner Object Storage (S3) for backups

This cluster stores backups in an **S3-compatible** bucket: Longhorn volume backups,
CNPG PostgreSQL backups, and Argo CD export/restore. We use **Hetzner Object Storage**,
which speaks the S3 API, so the same bucket + credentials work for all three.

The Terraform AWS provider is already configured for an S3-compatible endpoint in
`terraform/providers.tf` (`skip_credentials_validation`, `skip_metadata_api_check`,
`skip_requesting_account_id`, and `endpoints.s3 = var.longhorn_backup_s3_endpoint`), so all
you need to supply is a **bucket**, an **endpoint**, a **region**, and an **access/secret key**.

> If `terraform apply` fails on `aws_s3_object.validation_test` with a `403 Forbidden`
> (`s3.tf`), it means the bucket/credentials below are missing or wrong — this doc fixes that.

## 1. Create the bucket (Cloud Console)

1. Open the [Hetzner Cloud Console](https://console.hetzner.cloud/) and select your project.
2. Left menu → **Object Storage** → **Create Bucket**.
3. Configure:
   - **Location** — pick one (see the table below). Put the bucket in the same region as the
     cluster (`nbg1`/Nuremberg for this homelab) to minimize backup latency and egress.
   - **Name** — bucket names are **globally unique across all of Hetzner**, not just your
     project (e.g. `homelab-backups-<something-unique>`).
   - **Visibility** — choose **Private**. Backups must never be publicly readable.
4. Click **Create & Buy now**.

You can reuse a single bucket for all three backup consumers (Longhorn, PostgreSQL, Argo CD);
they write to different key prefixes.

## 2. Locations and endpoints

| Location   | Code   | S3 endpoint (region-level)          |
| ---------- | ------ | ----------------------------------- |
| Falkenstein| `fsn1` | `https://fsn1.your-objectstorage.com` |
| Nuremberg  | `nbg1` | `https://nbg1.your-objectstorage.com` |
| Helsinki   | `hel1` | `https://hel1.your-objectstorage.com` |

- **Endpoint** for the Terraform variables is the **region-level** URL above — do **not**
  prefix it with the bucket name. Hetzner uses virtual-hosted-style addressing, so requests
  resolve to `https://<bucket>.<code>.your-objectstorage.com` automatically.
- **Region** — Hetzner is lenient about the region string, but SigV4 needs *a* value. Use the
  **location code** (e.g. `nbg1`) to be safe. The repo default is `us-east-1`, which also works;
  prefer matching the location code.

## 3. Generate S3 credentials (Cloud Console)

S3 credentials are **project-scoped** — they can access every bucket in the project, and cannot
be shared across projects (without bucket policies). Generate them in the same project as the bucket.

1. Left menu → **Security** → top menu **S3 Credentials** → **Generate credentials**.
2. Enter a description (e.g. `terraform-homelab-backups`).
3. Copy **both** values:
   - **Access Key** (top box) → the `*_access_key` variables.
   - **Secret Key** (bottom box) → the `*_secret_key` variables.

> ⚠️ The **secret key is shown only once**. Once you close the dialog you cannot retrieve it
> again — save it immediately (into the encrypted tfvars, step 4). If lost, delete the pair
> and generate a new one.

## 4. Wire the values into Terraform

Credentials are **sensitive** and belong in the SOPS-encrypted tfvars, never in plaintext.
Edit them in place:

```bash
sops terraform/terraform.enc.tfvars
```

Set the variables (from `terraform/variables.tf`). One bucket + one key pair can populate all
three groups:

```hcl
# Longhorn volume backups (also drives aws_s3_object.validation_test in s3.tf)
longhorn_backup_enabled       = true
longhorn_backup_s3_endpoint   = "https://nbg1.your-objectstorage.com"
longhorn_backup_s3_bucket     = "homelab-backups-<unique>"
longhorn_backup_s3_region     = "nbg1"
longhorn_backup_s3_access_key = "<access-key>"
longhorn_backup_s3_secret_key = "<secret-key>"

# CNPG PostgreSQL backups (no region var; endpoint carries the location)
postgresql_backup_enabled       = true
postgresql_backup_s3_endpoint   = "https://nbg1.your-objectstorage.com"
postgresql_backup_s3_bucket     = "homelab-backups-<unique>"
postgresql_backup_s3_access_key = "<access-key>"
postgresql_backup_s3_secret_key = "<secret-key>"

# Argo CD export/restore
argocd_backup_enabled       = true
argocd_backup_s3_endpoint   = "https://nbg1.your-objectstorage.com"
argocd_backup_s3_bucket     = "homelab-backups-<unique>"
argocd_backup_s3_region     = "nbg1"
argocd_backup_s3_access_key = "<access-key>"
argocd_backup_s3_secret_key = "<secret-key>"
```

Then decrypt to the working tfvars and plan/apply:

```bash
./scripts/decrypt_secrets.sh
terraform -chdir=terraform plan
terraform -chdir=terraform apply
```

A successful apply writes `terraform-validation/test.json` into the bucket
(`aws_s3_object.validation_test`), which confirms the endpoint + credentials work end to end.

## Where the bucket is used in Terraform

The S3 bucket and credentials flow into these files:

| File | What it does |
| ---- | ------------ |
| [`terraform/variables.tf`](../terraform/variables.tf#L133) | Declares the `longhorn_backup_s3_*`, `postgresql_backup_s3_*`, and `argocd_backup_s3_*` variables. |
| [`terraform/providers.tf`](../terraform/providers.tf#L48) | Configures the AWS provider for the S3-compatible endpoint (`endpoints.s3`, `skip_*`, region/keys). |
| [`terraform/s3.tf`](../terraform/s3.tf#L11) | `aws_s3_object.validation_test` — uploads a probe object to validate credentials during `apply`. |
| [`terraform/longhorn.tf`](../terraform/longhorn.tf#L66) | Longhorn backup target `s3://<bucket>@<region>/` and the backup job's `AWS_*` env. |
| [`terraform/postgresql.tf`](../terraform/postgresql.tf#L85) | CNPG backup `destinationPath = s3://<bucket>` and endpoint/credentials. |
| [`terraform/argocd-backup.tf`](../terraform/argocd-backup.tf) | When `argocd_backup_enabled`: Secret `argocd-backup-s3`, RBAC, and CronJob `argocd-backup` (nightly export → S3). Not Argo-owned. |

## 5. Verify from the CLI (optional)

```bash
# aws-cli against the region-level endpoint
aws --endpoint-url https://nbg1.your-objectstorage.com \
    s3 ls s3://homelab-backups-<unique>/

# or upload a probe object
echo ok | aws --endpoint-url https://nbg1.your-objectstorage.com \
    s3 cp - s3://homelab-backups-<unique>/probe.txt
```

Export `AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY` (and optionally `AWS_ENDPOINT_URL`) in your
`.env` for these CLI checks — Terraform itself reads the credentials from the tfvars above, not
from the environment.

## Notes

- **Cost/lifecycle:** Object Storage is billed per GB stored + traffic. Consider a lifecycle
  policy to expire old backup objects if your backup jobs don't prune them.
- **One bucket, many prefixes:** keeping a single private bucket is fine; Longhorn, CNPG, and
  Argo CD use distinct key prefixes and won't collide.
- **Rotating keys:** generate a new pair, update the encrypted tfvars, `apply`, then delete the
  old pair in the Console.
