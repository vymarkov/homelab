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
    # ADR-038 (t3-relay.tf): mint keys and the Pocket ID client.
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.1"
    }
    pocketid = {
      source  = "trozz/pocketid"
      version = "~> 2.4.2"
    }
  }
}

provider "sops" {}

# Same implicit kubeconfig as terraform/ (KUBECONFIG / KUBE_CONFIG_PATH).
provider "kubernetes" {}

# ADR-038 (t3-relay.tf). Same endpoint and token as the module's provider.
provider "pocketid" {
  base_url  = coalesce(module.k8s.pocket_id_app_url, "https://pocket-id.invalid")
  api_token = local.secrets.pocket_id.api_token
}
