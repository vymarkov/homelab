#!/usr/bin/env nix-shell
#!nix-shell -i bash -p sops age

set -euo pipefail

# Decrypt terraform.tfvars for use with Terraform

sops decrypt ./terraform/terraform.enc.tfvars >terraform/terraform.tfvars
if [[ -f ./examples/disaster-recovery/terraform.enc.tfvars ]]; then
  sops decrypt ./examples/disaster-recovery/terraform.enc.tfvars >examples/disaster-recovery/terraform.tfvars
fi
if [[ -f ./terraform-talos/terraform.enc.tfvars ]]; then
  sops decrypt ./terraform-talos/terraform.enc.tfvars >terraform-talos/terraform.tfvars
fi
 
if [[ -f ./terraform-truenas-immich/terraform.enc.tfvars ]]; then
  sops decrypt ./terraform-truenas-immich/terraform.enc.tfvars >terraform-truenas-immich/terraform.tfvars
fi
