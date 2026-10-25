terraform {
  required_providers {
    sops = {
      source  = "carlpett/sops"
      version = "~> 1.0"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.35"
    }
  }
}

provider "sops" {}

# Same implicit kubeconfig as terraform/ (KUBECONFIG / KUBE_CONFIG_PATH).
provider "kubernetes" {}
