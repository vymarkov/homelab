terraform {
  required_providers {
    onepassword = {
      source  = "1Password/onepassword"
      version = "~> 3.4"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.35"
    }
  }
}

# Native env auth (no token in tfvars or git):
#   OP_SERVICE_ACCOUNT_TOKEN
# or Connect: OP_CONNECT_HOST + OP_CONNECT_TOKEN
# Docs: https://developer.1password.com/docs/terraform/
provider "onepassword" {}

# Same implicit kubeconfig as terraform/ (KUBECONFIG / KUBE_CONFIG_PATH).
provider "kubernetes" {}
