# eso-sops-provider (ADR-052). Namespace is a Terraform exception: TLS, age-key
# and Git-token Secrets must exist before the Helm release. Default off.

locals {
  eso_sops_provider_namespace  = "eso-sops-provider-system"
  eso_sops_provider_tls_secret = "eso-sops-provider-secrets-api-tls"
  eso_sops_provider_image_tag  = "v0.1.2"
  eso_sops_provider_sans = [
    "eso-sops-provider-secrets.eso-sops-provider-system.svc",
    "eso-sops-provider-secrets.eso-sops-provider-system.svc.cluster.local",
  ]
  # Decide the override from the cert only: the key is sensitive, and a
  # sensitive condition would mark the public caBundle output as sensitive.
  eso_sops_ca_override = var.eso_sops_ca_cert_pem != ""
  eso_sops_ca_cert_pem = var.eso_sops_provider_enabled ? (
    local.eso_sops_ca_override ? var.eso_sops_ca_cert_pem : tls_self_signed_cert.eso_sops_ca[0].cert_pem
  ) : ""
  eso_sops_ca_key_pem = var.eso_sops_provider_enabled ? (
    local.eso_sops_ca_override ? var.eso_sops_ca_key_pem : tls_private_key.eso_sops_ca[0].private_key_pem
  ) : ""
  eso_sops_ca_bundle_pem = var.eso_sops_provider_enabled ? join("\n", [
    for pem in concat([local.eso_sops_ca_cert_pem], var.eso_sops_additional_ca_pems) : trimspace(pem)
  ]) : ""
}

resource "kubernetes_namespace_v1" "eso_sops_provider" {
  count = var.eso_sops_provider_enabled ? 1 : 0

  metadata {
    name = local.eso_sops_provider_namespace
  }
}

resource "tls_private_key" "eso_sops_ca" {
  count = var.eso_sops_provider_enabled ? 1 : 0

  algorithm = "RSA"
  rsa_bits  = 4096
}

resource "tls_self_signed_cert" "eso_sops_ca" {
  count = var.eso_sops_provider_enabled ? 1 : 0

  private_key_pem       = tls_private_key.eso_sops_ca[0].private_key_pem
  is_ca_certificate     = true
  validity_period_hours = 87600
  allowed_uses          = ["cert_signing", "crl_signing", "digital_signature"]

  subject {
    common_name = "eso-sops-provider-ca"
  }
}

resource "time_rotating" "eso_sops_server" {
  count = var.eso_sops_provider_enabled ? 1 : 0

  rotation_days = 300
}

resource "tls_private_key" "eso_sops_server" {
  count = var.eso_sops_provider_enabled ? 1 : 0

  algorithm = "RSA"
  rsa_bits  = 2048

  lifecycle {
    replace_triggered_by = [time_rotating.eso_sops_server[0].id]
  }
}

resource "tls_cert_request" "eso_sops_server" {
  count = var.eso_sops_provider_enabled ? 1 : 0

  private_key_pem = tls_private_key.eso_sops_server[0].private_key_pem
  dns_names       = local.eso_sops_provider_sans

  subject {
    common_name = local.eso_sops_provider_sans[0]
  }
}

resource "tls_locally_signed_cert" "eso_sops_server" {
  count = var.eso_sops_provider_enabled ? 1 : 0

  cert_request_pem      = tls_cert_request.eso_sops_server[0].cert_request_pem
  ca_private_key_pem    = local.eso_sops_ca_key_pem
  ca_cert_pem           = local.eso_sops_ca_cert_pem
  validity_period_hours = 8760
  early_renewal_hours   = 720
  allowed_uses          = ["digital_signature", "key_encipherment", "server_auth"]

  lifecycle {
    replace_triggered_by = [time_rotating.eso_sops_server[0].id]
  }
}

resource "kubernetes_secret_v1" "eso_sops_provider_tls" {
  count = var.eso_sops_provider_enabled ? 1 : 0

  metadata {
    name      = local.eso_sops_provider_tls_secret
    namespace = kubernetes_namespace_v1.eso_sops_provider[0].metadata[0].name
  }

  type = "kubernetes.io/tls"

  data = {
    "tls.crt" = tls_locally_signed_cert.eso_sops_server[0].cert_pem
    "tls.key" = tls_private_key.eso_sops_server[0].private_key_pem
  }
}

resource "kubernetes_secret_v1" "secrets_repo_age_key" {
  count = var.eso_sops_provider_enabled ? 1 : 0

  metadata {
    name      = "secrets-repo-age-key"
    namespace = kubernetes_namespace_v1.eso_sops_provider[0].metadata[0].name
  }

  data = {
    "keys.txt" = var.sops_age_private_key
  }

  lifecycle {
    precondition {
      condition     = length(var.sops_age_private_key) > 0
      error_message = "sops_age_private_key must be non-empty when eso_sops_provider_enabled is true."
    }
  }
}

resource "kubernetes_secret_v1" "secrets_repo_token" {
  count = var.eso_sops_provider_enabled ? 1 : 0

  metadata {
    name      = "secrets-repo-token"
    namespace = kubernetes_namespace_v1.eso_sops_provider[0].metadata[0].name
  }

  data = {
    token = var.secrets_repo_read_token
  }

  lifecycle {
    precondition {
      condition     = length(var.secrets_repo_read_token) > 0
      error_message = "secrets_repo_read_token must be non-empty when eso_sops_provider_enabled is true."
    }
    precondition {
      condition     = length(var.secrets_repo_clone_url) > 0
      error_message = "secrets_repo_clone_url must be non-empty when eso_sops_provider_enabled is true."
    }
  }
}

resource "helm_release" "eso_sops_provider" {
  count = var.eso_sops_provider_enabled ? 1 : 0

  name = "eso-sops-provider"
  # Wrapper chart (ADR-060): upstream 0.1.2 vendored, values under its key.
  chart            = "${path.module}/../helm/charts/eso-sops-provider"
  namespace        = kubernetes_namespace_v1.eso_sops_provider[0].metadata[0].name
  create_namespace = false
  # Chart readiness stays failing until ClusterGitRepository syncs.
  # Root depends_on this release so CRDs exist, then creates that CR.
  # Helm wait=true would deadlock first apply. ESO Helm still waits.
  wait    = false
  timeout = 600

  values = [yamlencode({
    resourcePolicy = { enabled = contains(var.pod_resource_policy_bindings, "eso-sops-provider") }
    eso-sops-provider = {
      image = {
        tag = local.eso_sops_provider_image_tag
      }
      httpPlain = false
      webhook = {
        enabled = false
      }
      tls = {
        secretName = local.eso_sops_provider_tls_secret
      }
      networkPolicy = {
        enabled = false
      }
    }
  })]

  depends_on = [
    helm_release.external_secrets,
    kubernetes_secret_v1.eso_sops_provider_tls,
    kubernetes_secret_v1.secrets_repo_age_key,
    kubernetes_secret_v1.secrets_repo_token,
  ]
}

output "eso_sops_provider_ca_bundle" {
  description = "Base64 CA certificate for SecretStore webhook caBundle (ADR-052 D12/D13). Empty when the provider is off."
  value       = var.eso_sops_provider_enabled ? base64encode(local.eso_sops_ca_bundle_pem) : ""
  sensitive   = false
}

output "eso_sops_provider_server_cert_not_after" {
  description = "RFC3339 expiry of the provider server certificate. Empty when the provider is off."
  value       = var.eso_sops_provider_enabled ? tls_locally_signed_cert.eso_sops_server[0].validity_end_time : ""
}
