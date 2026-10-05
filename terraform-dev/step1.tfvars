# Step 1 — platform that plans before Application / DNSConfig CRDs exist.
# Flags only. Secrets stay in terraform.tfvars (gitignored).
#
#   terraform plan -var-file=step1.tfvars
# Later: -var-file=step2.tfvars then -var-file=step3.tfvars
#
# This file overrides the same keys in terraform.tfvars.
# See docs/terraform-dev-bootstrap.md.

tailscale_operator_enabled    = true
argocd_enabled                = true
argocd_ui_enabled             = true
argocd_dex_github_enabled     = true
sops_secrets_operator_enabled = true
coder_enabled                 = false

# CRD-backed manifests. Turn on in step 2, after the Helm releases exist.
argocd_root_app_enabled     = false
tailscale_dnsconfig_enabled = false

# Needs a Healthy Pocket ID API, or a Coder API. Not this step.
pocketid_oidc_enabled       = false
coder_template_enabled      = false
coder_external_auth_enabled = false

