#!/usr/bin/env nix-shell
#!nix-shell -i bash -p sops age

set -euo pipefail

# Decrypt terraform.tfvars for use with Terraform

sops decrypt ./terraform/terraform.enc.tfvars >terraform/terraform.tfvars
sops decrypt ./terraform-dr/terraform.enc.tfvars >terraform-dr/terraform.tfvars
