terraform {
  required_version = ">= 1.5.0"

  required_providers {
    sops = {
      source  = "carlpett/sops"
      version = "~> 1.0"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.35"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "3.1.1"
    }
  }
}

provider "sops" {}

# Aliased providers per DR cluster. Kubeconfig paths are hardcoded: the Justfile
# writes them at fixed locations, and the Justfile/CI drive Terraform with
# -target=module.k8s_<role>. See
# docs/superpowers/specs/2026-11-14-dr-single-root-dual-module-target-design.md.
provider "kubernetes" {
  alias       = "source"
  config_path = "${path.module}/../../kubeconfig-k3d-dr-source"
}

provider "kubernetes" {
  alias       = "recovery"
  config_path = "${path.module}/../../kubeconfig-k3d-dr-recovery"
}

provider "helm" {
  alias      = "source"
  kubernetes = { config_path = "${path.module}/../../kubeconfig-k3d-dr-source" }
}

provider "helm" {
  alias      = "recovery"
  kubernetes = { config_path = "${path.module}/../../kubeconfig-k3d-dr-recovery" }
}
