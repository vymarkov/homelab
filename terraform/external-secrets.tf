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

  values = concat(
    [file("${path.module}/helm-values/external-secrets-resources.yaml")],
    contains(var.pod_resource_policy_bindings, "external-secrets") ? [file("${path.module}/helm-values/external-secrets-resource-policy.yaml")] : [],
  )
}
