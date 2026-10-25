# Manage Tailscale ACL policy
# This preserves your existing ACL while adding tag:k8s for the K8s operator
resource "tailscale_acl" "this" {
  # count = var.tailscale_operator_enabled ? 1 : 0
  count = 0

  acl = jsonencode({
    // Define tag owners
    // - admins can assign k8s-operator tag (for the operator itself)
    // - k8s-operator can assign k8s tag (for ingress/egress proxies it creates)
    tagOwners = {
      "tag:k8s-operator" = ["autogroup:admin"]
      "tag:k8s"          = ["autogroup:admin", "tag:k8s-operator"]
    }

    // Grants - allow all connections (matches your existing config)
    grants = [
      { src = ["*"], dst = ["*"], ip = ["*"] }
    ]

    // SSH access rules
    ssh = [
      {
        action = "check"
        src    = ["autogroup:member"]
        dst    = ["autogroup:self"]
        users  = ["autogroup:nonroot", "root"]
      }
    ]

    // Preserve existing Mullvad exit node attributes
    nodeAttrs = [
      { target = ["100.83.13.7"], attr = ["mullvad"] },
      { target = ["100.74.221.65"], attr = ["mullvad"] },
      { target = ["100.89.88.75"], attr = ["mullvad"] },
      { target = ["100.112.135.85"], attr = ["mullvad"] },
      { target = ["100.111.60.127"], attr = ["mullvad"] }
    ]
  })
}

# Create OAuth client for the Kubernetes operator
resource "tailscale_oauth_client" "k8s_operator" {
  count = var.tailscale_operator_enabled ? 1 : 0

  description = "Tailscale Kubernetes Operator"
  scopes      = ["devices:core", "auth_keys"]
  tags        = ["tag:k8s-operator"]

  # depends_on = [tailscale_acl.this]
}

# Deploy Tailscale operator via Helm
resource "helm_release" "tailscale_operator" {
  count = var.tailscale_operator_enabled ? 1 : 0

  name             = "tailscale-operator"
  repository       = "https://pkgs.tailscale.com/helmcharts"
  chart            = "tailscale-operator"
  namespace        = "tailscale-system"
  create_namespace = true

  set_sensitive = [
    {
      name  = "oauth.clientId"
      value = tailscale_oauth_client.k8s_operator[0].id
    },
    {
      name  = "oauth.clientSecret"
      value = tailscale_oauth_client.k8s_operator[0].key
    }
  ]

  # Phase 2 only (ADR-021 hostname/proxy). Setting hostname on every apply
  # renames the live operator (chart default tailscale-operator) and mints a
  # new cert. Leave the chart defaults until backstage_remote_reader_enabled.
  set = var.backstage_remote_reader_enabled ? [
    {
      name  = "operatorConfig.hostname"
      value = "tailscale-operator${local.ts_suffix}"
    },
    {
      name  = "apiServerProxyConfig.mode"
      value = "noauth"
    },
  ] : null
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
