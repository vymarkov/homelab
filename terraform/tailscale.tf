# Create OAuth client for the Kubernetes operator
resource "tailscale_oauth_client" "k8s_operator" {
  count = var.tailscale_operator_enabled ? 1 : 0

  description = "Tailscale Kubernetes Operator"
  scopes      = ["devices:core", "auth_keys"]
  tags        = ["tag:k8s-operator"]

}

# Deploy Tailscale operator via Helm
resource "helm_release" "tailscale_operator" {
  count = var.tailscale_operator_enabled ? 1 : 0

  name = "tailscale-operator"
  # Wrapper chart (ADR-060): upstream 1.102.4 vendored, values under its key.
  chart            = "${path.module}/../helm/charts/tailscale-operator"
  namespace        = "tailscale-system"
  create_namespace = true

  set_sensitive = [
    {
      name  = "tailscale-operator.oauth.clientId"
      value = tailscale_oauth_client.k8s_operator[0].id
    },
    {
      name  = "tailscale-operator.oauth.clientSecret"
      value = tailscale_oauth_client.k8s_operator[0].key
    }
  ]

  # Phase 2 only (ADR-021 hostname/proxy). Setting hostname on every apply
  # renames the live operator (chart default tailscale-operator) and mints a
  # new cert. Leave the chart defaults until backstage_remote_reader_enabled.
  set = var.backstage_remote_reader_enabled ? [
    {
      name  = "tailscale-operator.operatorConfig.hostname"
      value = "tailscale-operator${local.ts_suffix}"
    },
    {
      name  = "tailscale-operator.apiServerProxyConfig.mode"
      value = "noauth"
    },
  ] : null

  values = [yamlencode({
    resourcePolicy = {
      for kind in ["operator", "proxy", "nameserver"] :
      kind => { enabled = contains(var.pod_resource_policy_bindings, "tailscale-${kind}") }
    }
  })]
}

# Hairpin Ingress proxies need privileged/sysctler containers. Default PSA
# baseline blocks them after experimental-forward-cluster-traffic-via-ingress.
resource "kubernetes_labels" "tailscale_system_psa" {
  count = var.tailscale_operator_enabled ? 1 : 0

  api_version = "v1"
  kind        = "Namespace"
  metadata {
    name = "tailscale-system"
  }
  labels = {
    "pod-security.kubernetes.io/enforce" = "privileged"
    "pod-security.kubernetes.io/audit"   = "privileged"
    "pod-security.kubernetes.io/warn"    = "privileged"
  }

  depends_on = [helm_release.tailscale_operator]
}
