terraform {
  required_providers {
    helm = {
      source  = "hashicorp/helm"
      version = "3.1.1"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.35"
    }
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "~> 4.48"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}

provider "kubernetes" {
  # config_path    = "/home/brucewayne/k8s-homelab/.kube/config"
}

provider "helm" {
  kubernetes = {
    # config_path  = "/home/brucewayne/k8s-homelab/.kube/config"
  }

  registries = [
  ]
}

provider "cloudflare" {
  api_token = var.cloudflare_api_token
}

