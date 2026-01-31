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
    tailscale = {
      source  = "tailscale/tailscale"
      version = "~> 0.18"
    }
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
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

provider "tailscale" {
  oauth_client_id     = var.tailscale_oauth_client_id
  oauth_client_secret = var.tailscale_oauth_client_secret
}

provider "aws" {
  region     = var.longhorn_backup_s3_region
  access_key = var.longhorn_backup_s3_access_key
  secret_key = var.longhorn_backup_s3_secret_key

  # Support S3-compatible endpoints (MinIO, Backblaze, etc.)
  skip_credentials_validation = true
  skip_metadata_api_check     = true
  skip_requesting_account_id  = true

  endpoints {
    s3 = var.longhorn_backup_s3_endpoint
  }
}

