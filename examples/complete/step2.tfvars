# Step 2 — Application and DNSConfig, after those CRDs exist.
#   terraform plan -var-file=step1.tfvars -var-file=step2.tfvars

argocd_root_app_enabled     = true
tailscale_dnsconfig_enabled = false
coder_enabled               = true
