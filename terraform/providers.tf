terraform {
  # 1.9+: cross-variable validation (var.base_domain checks other variables).
  required_version = ">= 1.9.0"

  required_providers {
    helm = {
      source  = "hashicorp/helm"
      version = "3.1.1"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.35"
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
    pocketid = {
      # Trozz upstream — v2.4.0+ fixes /secrets on Pocket ID >=2.14 (Trozz#96/#97).
      source  = "trozz/pocketid"
      version = "~> 2.4.2"
    }
    coderd = {
      source  = "coder/coderd"
      version = "~> 0.0.27"
    }
    argocd = {
      source  = "argoproj-labs/argocd"
      version = "~> 7.11"
    }
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "~> 5.29"
    }
    # ADR-039: Ed25519 mint key for the T3 relay (t3-relay.tf).
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.1"
    }
    # ADR-052: server-certificate renewal trigger (eso-sops-provider.tf).
    time = {
      source  = "hashicorp/time"
      version = "~> 0.12"
    }
  }
}

# Empty proxy config: lets callers (e.g. examples/disaster-recovery) pass an
# aliased helm provider, while the root (prod) uses the default from env.
provider "helm" {}

provider "tailscale" {
  oauth_client_id     = var.tailscale_oauth_client_id
  oauth_client_secret = var.tailscale_oauth_client_secret
}

provider "aws" {
  region     = var.argocd_backup_s3_region
  access_key = var.argocd_backup_s3_access_key
  secret_key = var.argocd_backup_s3_secret_key

  # Support S3-compatible endpoints (MinIO, Backblaze, etc.)
  skip_credentials_validation = true
  skip_metadata_api_check     = true
  skip_requesting_account_id  = true

  endpoints {
    s3 = var.argocd_backup_s3_endpoint
  }
}

# ADR-006 Layer 3 — OIDC clients after Pocket IdP is Healthy. base_url matches
# ConfigMap APP_URL (MagicDNS) unless pocketid_base_url_override is set (DR CI
# port-forward). api_token = POCKETID_API_TOKEN / var (UUID set before plan;
# same value as Secret STATIC_API_KEY).
provider "pocketid" {
  base_url = (
    var.pocketid_base_url_override != ""
    ? var.pocketid_base_url_override
    : local.pocket_id_app_url
  )
  api_token = var.pocketid_api_token
}

# ADR-008 — publish templates after platform-coder is Healthy.
# url matches CODER_ACCESS_URL; token from SOPS tfvars (coder tokens create).
provider "coderd" {
  url   = local.coder_access_url
  token = var.coderd_api_token
}

# ADR-022 — mint account JWT via kube port-forward to argocd-server.
# This provider uses KUBECONFIG / current-context (not KUBE_CONFIG_PATH,
# which helm/kubernetes use). Every plan/apply that Reads
# argocd_account_token still InitClients: live forward + admin login.
# Configure() is lazy otherwise. helm_release.wait before the token
# resource. plain_text: server.insecure HTTP.
provider "argocd" {
  username                    = "admin"
  password                    = try(random_password.argocd_admin[0].result, "")
  port_forward_with_namespace = "argocd"
  plain_text                  = true
  insecure                    = true
}


# ADR-036: always configured (a provider cannot be counted); the 40-char placeholder only passes token-shape validation, resources and data are gated on the real token.
provider "cloudflare" {
  api_token = local.cloudflare_public_enabled ? var.cloudflare_api_token : "not_configured_0000000000000000000000000"
}
