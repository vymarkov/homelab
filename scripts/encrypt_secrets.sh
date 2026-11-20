#!/usr/bin/env nix-shell
#!nix-shell -i bash -p sops age

set -euo pipefail

# Encrypt terraform.tfvars for use with Terraform
sops encrypt ./terraform/terraform.tfvars >terraform/terraform.enc.tfvars
if [[ -f ./examples/disaster-recovery/terraform.tfvars ]]; then
  sops encrypt ./examples/disaster-recovery/terraform.tfvars >examples/disaster-recovery/terraform.enc.tfvars
fi

