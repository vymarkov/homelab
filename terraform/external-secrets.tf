# External Secrets Operator (ADR-052). Chart 3.0.0 is the supported minor
# as of 2026-12-19. Default off; examples/complete enables it with dummy secrets.

resource "helm_release" "external_secrets" {
  count = var.external_secrets_enabled ? 1 : 0

  name             = "external-secrets"
  repository       = "https://charts.external-secrets.io"
  chart            = "external-secrets"
  version          = "3.0.0"
  namespace        = "external-secrets"
  create_namespace = true
  wait             = true
  timeout          = 600

  values = [file("${path.module}/helm-values/external-secrets-resources.yaml")]
}

# The chart creates this namespace, so only the label is managed here (as
# kubernetes_labels.tailscale_system_psa). After the release: resources first (ADR-060).
resource "kubernetes_labels" "external_secrets_resource_policy" {
  count = var.external_secrets_enabled ? 1 : 0

  api_version = "v1"
  kind        = "Namespace"
  metadata {
    name = "external-secrets"
  }
  labels = {
    "resource-policy" = "enforce-resources"
  }

  depends_on = [helm_release.external_secrets]
}
