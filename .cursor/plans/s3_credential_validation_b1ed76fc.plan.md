---
name: S3 Credential Validation
overview: Create an `s3.tf` file that uploads a test file to S3 during Terraform apply, providing immediate validation that S3 credentials are correctly configured before backup jobs attempt to use them.
todos:
  - id: update-providers
    content: Add AWS provider to providers.tf with S3-compatible endpoint configuration
    status: completed
  - id: create-s3-tf
    content: Create s3.tf with validation variable and aws_s3_object resource
    status: completed
  - id: update-todo
    content: Mark TODO item as complete in TODO.md
    status: completed
---

# S3 Credential Validation via Terraform

## Problem

Backup configurations for Longhorn and PostgreSQL rely on S3 credentials that are only validated when backup jobs run. If credentials are misconfigured, backups silently fail. This creates a "fail fast" mechanism by validating S3 access during `terraform apply`.

## Approach

Add the AWS provider (which supports S3-compatible endpoints like MinIO, Backblaze B2, etc.) and create a simple test object in the S3 bucket. If credentials are invalid or the bucket is inaccessible, Terraform will fail immediately with a clear error.

## Implementation

### 1. Update [providers.tf](terraform/providers.tf)

Add the AWS provider with S3-compatible endpoint support:

```hcl
aws = {
  source  = "hashicorp/aws"
  version = "~> 5.0"
}
```

Configure the provider to use the Longhorn S3 credentials (since both share the same credentials):

```hcl
provider "aws" {
  region     = var.longhorn_backup_s3_region
  access_key = var.longhorn_backup_s3_access_key
  secret_key = var.longhorn_backup_s3_secret_key

  # Support S3-compatible endpoints (MinIO, Backblaze, etc.)
  skip_credentials_validation = true
  skip_metadata_api_check     = true
  skip_requesting_account_id  = true

  endpoints {
    s3 = var.longhorn_backup_s3_endpoint
  }
}
```

### 2. Create [s3.tf](terraform/s3.tf)

New file with:

- **Enable variable** - `s3_validation_enabled` (follows the pattern of other components)
- **Test object resource** - Uploads a small JSON file with metadata (timestamp, workspace info)
- **Conditional creation** - Only runs when backup is enabled AND validation is enabled
```hcl
# S3 credential validation
# Uploads a test file to verify S3 credentials work before backup jobs run

variable "s3_validation_enabled" {
  description = "Enable S3 credential validation by uploading a test file"
  type        = bool
  default     = true
}

resource "aws_s3_object" "validation_test" {
  count = var.longhorn_backup_enabled && var.s3_validation_enabled ? 1 : 0

  bucket       = var.longhorn_backup_s3_bucket
  key          = "terraform-validation/test.json"
  content_type = "application/json"
  content = jsonencode({
    validated_at = timestamp()
    source       = "terraform"
    message      = "S3 credentials validated successfully"
  })
}
```


### 3. Update [variables.tf](terraform/variables.tf) (optional)

Add the new variable definition if keeping it in the central variables file instead of s3.tf.

## File Structure

```
terraform/
├── providers.tf    # Add AWS provider
├── s3.tf           # NEW: S3 validation resource
└── variables.tf    # Optional: s3_validation_enabled variable
```

## Validation Flow

```mermaid
flowchart TD
    A[terraform apply] --> B{longhorn_backup_enabled?}
    B -->|No| C[Skip validation]
    B -->|Yes| D{s3_validation_enabled?}
    D -->|No| C
    D -->|Yes| E[Upload test.json to S3]
    E -->|Success| F[Continue with other resources]
    E -->|Failure| G[Fail immediately with clear error]
```

## Notes

- The test file is uploaded to `terraform-validation/test.json` - a separate path from actual backups
- Uses `timestamp()` to ensure the file is always updated on apply (useful for re-validating)
- The AWS provider settings (`skip_credentials_validation`, etc.) are required for S3-compatible endpoints
- If you later want separate validation for PostgreSQL S3 (if credentials diverge), a second provider alias can be added