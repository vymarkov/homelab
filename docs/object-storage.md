# Object storage (S3) for backups

This cluster stores backups in an **S3-compatible** bucket: CNPG PostgreSQL backups
and Argo CD export/restore. Any service that speaks the S3 API works — Garage, MinIO,
or a hosted S3-compatible offering — so the same bucket and credentials work for every
consumer. The Terraform AWS provider is pointed at the endpoint of **your** provider.

The Terraform AWS provider is already configured for an S3-compatible endpoint in
`terraform/providers.tf` (`skip_credentials_validation`, `skip_metadata_api_check`,
`skip_requesting_account_id`, and `endpoints.s3 = var.argocd_backup_s3_endpoint`), so all
you need to supply is a **bucket**, an **endpoint**, a **region**, and an **access/secret key**.

> If `terraform apply` fails on `aws_s3_object.validation_test` with a `403 Forbidden`
> (`s3.tf`), it means the bucket/credentials below are missing or wrong — this doc fixes that.

## 1. Create a bucket

In your provider's console, create a private bucket in a region close to the
cluster. Choose a name allowed by that provider. Backups must never be publicly
readable.

You can reuse a single bucket for both backup consumers (PostgreSQL, Argo CD);
they write to different key prefixes.

## 2. Find the endpoint and region

Use the S3 endpoint and signing region documented by your provider. Set the
endpoint to the service URL, without a bucket-name prefix, unless the provider
specifically documents otherwise. Providers differ in virtual-hosted versus
path-style addressing; use the style supported by the endpoint.

## 3. Generate S3 credentials

Create an access key and secret key in your provider's console. Grant only the
bucket permissions needed by the enabled backup services. Some providers show
the secret only once; store both values directly in encrypted tfvars and never
in a plaintext file or commit.

## 4. Wire the values into Terraform

Credentials are **sensitive** and belong in the SOPS-encrypted tfvars, never in plaintext.
Edit them in place:

```bash
sops <deployment-root>/terraform.enc.tfvars
```

Set the variables (from `terraform/variables.tf`). One bucket + one key pair can populate both
groups:

```hcl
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

Then plan/apply from the deployment root (private `homelab-infra` repo):

```bash
terraform -chdir=<deployment-root> plan
terraform -chdir=<deployment-root> apply
```

A successful apply writes `terraform-validation/test.json` into the bucket
(`aws_s3_object.validation_test`), which confirms the endpoint + credentials work end to end.

## Where the bucket is used in Terraform

The S3 bucket and credentials flow into these files:

| File | What it does |
| ---- | ------------ |
| [`terraform/variables.tf`](../terraform/variables.tf) | Declares the `postgresql_backup_s3_*` and `argocd_backup_s3_*` variables. |
| [`terraform/providers.tf`](../terraform/providers.tf#L48) | Configures the AWS provider for the S3-compatible endpoint (`endpoints.s3`, `skip_*`, region/keys). |
| [`terraform/s3.tf`](../terraform/s3.tf) | `aws_s3_object.validation_test` — uploads a probe object to the Argo CD backup bucket during `apply` when `argocd_backup_enabled` is true. |
| [`terraform/postgresql.tf`](../terraform/postgresql.tf) | CNPG backup `destinationPath = s3://<bucket>` and endpoint/credentials. |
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

- **Cost/lifecycle:** hosted object storage is billed per GB stored + traffic by
  most providers. Consider a lifecycle policy to expire old backup objects if your backup
  jobs don't prune them.
- **One bucket, many prefixes:** keeping a single private bucket is fine; CNPG and
  Argo CD use distinct key prefixes and won't collide.
- **Rotating keys:** generate a new pair, update the encrypted tfvars, `apply`, then delete the
  old pair in your provider's console.
