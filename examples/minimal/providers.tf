terraform {
  required_version = ">= 1.9.0"

  required_providers {
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.35"
    }
  }
}

# Same implicit kubeconfig as terraform/ (KUBECONFIG / KUBE_CONFIG_PATH).
provider "kubernetes" {}
