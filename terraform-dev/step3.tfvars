# Step 3 — flags commented out of step 2. Pocket ID and Coder APIs must be up.
#   terraform plan -var-file=step1.tfvars -var-file=step2.tfvars -var-file=step3.tfvars

coder_enabled               = true
pocketid_oidc_enabled       = true
# coderd_template is commented out in terraform/coder-workspaces.tf.
# coder_template_enabled      = true
coder_external_auth_enabled = true
