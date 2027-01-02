# sops-secrets-operator (ADR-003) — platform in-cluster SOPS + age
# Chart pin 0.22.0 (helm/charts/sops-secrets-operator/Chart.yaml) matches k8s 1.33 matrix (see argocd/platform/sops-secrets-operator/).
# Age private key ends up in Terraform state; never commit plaintext keys to Git.

locals {
  sops_namespace = "sops"
}

# Namespace must exist before the Secret (Helm mounts it at install).
resource "kubernetes_namespace_v1" "sops" {
  count = var.sops_secrets_operator_enabled ? 1 : 0

  metadata {
    name = local.sops_namespace
  }
}

resource "kubernetes_secret_v1" "sops_age_key_file" {
  count = var.sops_secrets_operator_enabled ? 1 : 0

  metadata {
    name      = "sops-age-key-file"
    namespace = kubernetes_namespace_v1.sops[0].metadata[0].name
  }

  data = {
    key = var.sops_age_private_key
  }

  lifecycle {
    precondition {
      condition     = length(var.sops_age_private_key) > 0
      error_message = "sops_age_private_key must be non-empty when sops_secrets_operator_enabled is true (tfvars or TF_VAR_sops_age_private_key)."
    }
  }
}

resource "helm_release" "sops_secrets_operator" {
  count = var.sops_secrets_operator_enabled ? 1 : 0

  name = "sops-secrets-operator"
  # Wrapper chart (ADR-060): upstream 0.22.0 vendored, values under its key.
  chart     = "${path.module}/../helm/charts/sops-secrets-operator"
  namespace = local.sops_namespace

  # Namespace is managed above so the age Secret can exist before install.
  create_namespace = false

  values = [yamlencode({
    resourcePolicy = { enabled = contains(var.pod_resource_policy_bindings, "sops-secrets-operator") }
    sops-secrets-operator = {
      secretsAsFiles = [{
        mountPath  = "/etc/sops-age-key-file"
        name       = "sops-age-key-file"
        secretName = "sops-age-key-file"
      }]
      extraEnv = [{
        name  = "SOPS_AGE_KEY_FILE"
        value = "/etc/sops-age-key-file/key"
      }]
    }
  }), file("${path.module}/helm-values/sops-secrets-operator-resources.yaml")]

  depends_on = [kubernetes_secret_v1.sops_age_key_file]
}
