# S3 credential validation
# Uploads a test file to verify S3 credentials work before backup jobs run
# This ensures credentials are validated during terraform apply, not when backups run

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
