# Backstage public URL surface (ADR-018). Terraform owns ConfigMap
# backstage-public and the Tailscale Ingress; the workload (Helm) stays Argo
# Application app-backstage. All of it lives in the shared namespace
# platform-apps (ADR-019, terraform/namespaces.tf), which exists before Argo
# syncs, so Secret/backstage-oidc (written by pocket-id-operator, ADR-037) lands there first.

locals {
  backstage_ts_host = "backstage${local.ts_suffix}"
  backstage_url     = "https://${local.backstage_ts_host}.${local.base_domain}"
  backstage_service = "backstage" # = fullnameOverride in argocd/apps/backstage/values.yaml
  backstage_port    = 7007

  # Keys, FQDNs and titles are not secret; tokens never leave Secret/backstage-clusters.
  backstage_remotes = nonsensitive({
    for k, v in var.backstage_remote_clusters : k => { fqdn = v.fqdn, title = v.title }
  })
  backstage_k8s_clusters = concat(
    [{
      name              = var.env
      title             = "${var.env} (local)"
      url               = "https://kubernetes.default.svc" # required, ignored in-cluster (ADR-021 F2)
      authProvider      = "serviceAccount"                 # no token: in-cluster client
      skipMetricsLookup = false                            # local PodMetrics (ADR-021)
    }],
    [for name, c in local.backstage_remotes : {
      name                = name
      title               = coalesce(c.title, name)
      url                 = "https://${c.fqdn}"
      authProvider        = "serviceAccount"
      serviceAccountToken = { "$file" = "/var/run/secrets/backstage-clusters/${name}" }
      skipMetricsLookup   = true # remotes: no metrics.k8s.io on RoleBindings yet
    }],
  )
  backstage_remote_reader_namespaces = toset([
    "argocd", "atuin", "coder", "pocket-id", "platform-apps",
  ])

  # In-cluster Argo CD HTTP (helm_release.argocd, server.insecure, Service port 80).
  backstage_argocd_url           = "http://argocd-server.argocd.svc.cluster.local"
  backstage_argocd_token_enabled = var.backstage_enabled && var.argocd_enabled
  backstage_argocd_instances = local.backstage_argocd_token_enabled ? [{
    name  = "local"
    url   = local.backstage_argocd_url
    token = "$${ARGOCD_AUTH_TOKEN}"
  }] : []

  # ADR-024: token is SOPS-held; TF never mints it (coderd v0.0.30 has no token resource).
  backstage_coder_enabled  = var.backstage_enabled && var.coder_enabled && var.backstage_coder_token != ""
  backstage_coder_base_url = "http://${local.coder_service}.${local.coder_namespace}.svc.cluster.local"
}

resource "kubernetes_config_map_v1" "backstage_public" {
  count = var.backstage_enabled ? 1 : 0

  metadata {
    name      = "backstage-public"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }

  data = {
    BACKSTAGE_BASE_URL     = local.backstage_url
    AUTH_OIDC_METADATA_URL = "${local.pocket_id_app_url}/.well-known/openid-configuration"
  }
}

# Tailscale Serve — host must match BACKSTAGE_BASE_URL; chart ingress disabled in Argo values.
resource "kubernetes_ingress_v1" "backstage_tailscale" {
  count = var.backstage_enabled && var.tailscale_operator_enabled ? 1 : 0

  metadata {
    name        = "backstage"
    namespace   = kubernetes_namespace_v1.platform_apps.metadata[0].name
    annotations = merge(local.tailscale_ingress_annotations, local.homepage_annotations["backstage"])
  }

  spec {
    ingress_class_name = "tailscale"

    tls {
      hosts = [local.backstage_ts_host]
    }

    rule {
      http {
        path {
          path      = "/"
          path_type = "Prefix"
          backend {
            service {
              name = local.backstage_service
              port {
                number = local.backstage_port
              }
            }
          }
        }
      }
    }
  }
}

# ADR-005 bootstrap/seed exception (same as Secret/coder-github-external-auth)
# — not a Git SopsSecret. Reuses the Argo CD repo token (owner decision, 2026-10-25):
# read-only Contents on vymarkov/homelab (ADR-018 §5). One rotation in the
# SOPS tfvars updates both Secrets on the next apply; then restart Backstage.
resource "kubernetes_secret_v1" "backstage_github" {
  count = var.backstage_enabled ? 1 : 0

  metadata {
    name      = "backstage-github"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }

  data = {
    GITHUB_TOKEN = var.argocd_github_token
  }

  lifecycle {
    precondition {
      condition     = length(var.argocd_github_token) > 0
      error_message = "backstage_enabled requires argocd_github_token (Backstage reuses it for the private catalog-info.yaml, ADR-018 §5)."
    }
  }
}

# ADR-021: read-only in-cluster access for plugin-kubernetes. Never secrets.
resource "kubernetes_cluster_role_v1" "backstage_read_only" {
  count = var.backstage_enabled ? 1 : 0

  metadata {
    name = "backstage-read-only"
  }

  rule {
    api_groups = [""]
    resources  = ["pods", "pods/log", "services"]
    verbs      = ["get", "list", "watch"]
  }

  rule {
    api_groups = ["apps"]
    resources  = ["deployments", "replicasets", "statefulsets", "daemonsets"]
    verbs      = ["get", "list", "watch"]
  }

  rule {
    api_groups = ["networking.k8s.io"]
    resources  = ["ingresses"]
    verbs      = ["get", "list", "watch"]
  }

  rule {
    api_groups = ["autoscaling"]
    resources  = ["horizontalpodautoscalers"]
    verbs      = ["get", "list", "watch"]
  }

  rule {
    api_groups = ["batch"]
    resources  = ["jobs", "cronjobs"]
    verbs      = ["get", "list", "watch"]
  }

  # Pod table CPU/MEMORY (plugin-kubernetes-backend). Namespaced PodMetrics
  # only; no nodes. Remotes stay skipMetricsLookup=true until RoleBindings
  # include this apiGroup.
  rule {
    api_groups = ["metrics.k8s.io"]
    resources  = ["pods"]
    verbs      = ["get", "list"]
  }
}

resource "kubernetes_cluster_role_binding_v1" "backstage_read_only" {
  count = var.backstage_enabled ? 1 : 0

  metadata {
    name = "backstage-read-only"
  }

  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "ClusterRole"
    name      = kubernetes_cluster_role_v1.backstage_read_only[0].metadata[0].name
  }

  subject {
    kind      = "ServiceAccount"
    name      = "backstage"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }
}

# ADR-022: JWT for account backstage. Provider port-forwards to
# argocd-server (InitClients only here). No expiry: service token.
resource "argocd_account_token" "backstage" {
  count   = local.backstage_argocd_token_enabled ? 1 : 0
  account = "backstage"

  depends_on = [helm_release.argocd]
}

# Local Argo CD instance for the community plugin. Token lives in
# Secret/backstage-argocd (env ARGOCD_AUTH_TOKEN); never in this ConfigMap.
# No token resource → instances: [] (avoids default admin/password fallback).
# depends_on Secret: Reloader reloadOnCreate=true (ADR-015). A CM-first
# create restarts Backstage before ARGOCD_AUTH_TOKEN exists.
resource "kubernetes_config_map_v1" "backstage_argocd" {
  count = var.backstage_enabled ? 1 : 0

  metadata {
    name      = "backstage-argocd"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }

  data = {
    "app-config.argocd.yaml" = yamlencode({
      argocd = {
        appLocatorMethods = [{
          type      = "config"
          instances = local.backstage_argocd_instances
        }]
      }
    })
  }

  depends_on = [kubernetes_secret_v1.backstage_argocd]
}

resource "kubernetes_secret_v1" "backstage_argocd" {
  count = local.backstage_argocd_token_enabled ? 1 : 0

  metadata {
    name      = "backstage-argocd"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }

  data = {
    ARGOCD_AUTH_TOKEN = argocd_account_token.backstage[0].jwt
  }
}

# ADR-024: ConfigMap always exists when Backstage is on so extraAppConfig
# never dangles. Secret only when Coder + token are set. depends_on Secret
# avoids Reloader restarting before CODER_SESSION_TOKEN exists.
resource "kubernetes_config_map_v1" "backstage_coder" {
  count = var.backstage_enabled ? 1 : 0

  metadata {
    name      = "backstage-coder"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }

  data = {
    "app-config.coder.yaml" = local.backstage_coder_enabled ? yamlencode({
      coder = {
        baseUrl     = local.backstage_coder_base_url
        externalUrl = local.coder_access_url
        token       = "$${CODER_SESSION_TOKEN}"
        workspaces = {
          statuses        = ["running"]
          cacheTtlSeconds = 30
        }
      }
      }) : yamlencode({
      coder = {}
    })
  }

  depends_on = [kubernetes_secret_v1.backstage_coder]
}

resource "kubernetes_secret_v1" "backstage_coder" {
  count = local.backstage_coder_enabled ? 1 : 0

  metadata {
    name      = "backstage-coder"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }

  data = {
    CODER_SESSION_TOKEN = var.backstage_coder_token
  }
}

resource "kubernetes_config_map_v1" "backstage_kubernetes" {
  count = var.backstage_enabled ? 1 : 0

  metadata {
    name      = "backstage-kubernetes"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }

  data = {
    "app-config.kubernetes.yaml" = yamlencode({
      kubernetes = {
        serviceLocatorMethod = { type = "multiTenant" }
        clusterLocatorMethods = [{
          type     = "config"
          clusters = local.backstage_k8s_clusters
        }]
        objectTypes = [
          "pods", "services", "deployments", "replicasets", "statefulsets",
          "daemonsets", "ingresses", "horizontalpodautoscalers", "jobs", "cronjobs",
        ]
      }
    })
  }
}

resource "kubernetes_secret_v1" "backstage_clusters" {
  count = var.backstage_enabled && length(local.backstage_remotes) > 0 ? 1 : 0

  metadata {
    name      = "backstage-clusters"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }

  data = { for k, v in var.backstage_remote_clusters : k => v.token }
}

output "backstage_url" {
  description = "Backstage base URL (Tailscale MagicDNS)"
  value       = var.backstage_enabled ? local.backstage_url : null
}

# ADR-021 Phase 2 serving side. Off unless backstage_remote_reader_enabled.
resource "kubernetes_service_account_v1" "backstage_remote_reader" {
  count = var.backstage_remote_reader_enabled ? 1 : 0

  metadata {
    name      = "backstage-remote-reader"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }

  automount_service_account_token = false

  lifecycle {
    precondition {
      condition     = var.backstage_enabled && var.tailscale_operator_enabled
      error_message = "backstage_remote_reader_enabled requires backstage_enabled and tailscale_operator_enabled (ADR-021)."
    }
  }
}

resource "kubernetes_secret_v1" "backstage_remote_reader_token" {
  count = var.backstage_remote_reader_enabled ? 1 : 0

  metadata {
    name      = "backstage-remote-reader-token"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
    annotations = {
      "kubernetes.io/service-account.name" = kubernetes_service_account_v1.backstage_remote_reader[0].metadata[0].name
    }
  }

  type = "kubernetes.io/service-account-token"
}

resource "kubernetes_role_binding_v1" "backstage_remote_reader" {
  for_each = var.backstage_remote_reader_enabled ? local.backstage_remote_reader_namespaces : toset([])

  metadata {
    name      = "backstage-remote-reader"
    namespace = each.key
  }

  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "ClusterRole"
    name      = "backstage-read-only"
  }

  subject {
    kind      = "ServiceAccount"
    name      = "backstage-remote-reader"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }

  depends_on = [kubernetes_cluster_role_v1.backstage_read_only]
}

# Consumer side: one egress ExternalName Service per remote (ADR-021 N1).
resource "kubernetes_service_v1" "backstage_k8s_remote" {
  for_each = var.backstage_enabled ? local.backstage_remotes : {}

  metadata {
    name      = "backstage-k8s-${each.key}"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
    annotations = {
      "tailscale.com/tailnet-fqdn" = each.value.fqdn
    }
  }

  spec {
    type          = "ExternalName"
    external_name = "placeholder"
  }

  lifecycle {
    ignore_changes = [spec[0].external_name]
    precondition {
      condition     = var.tailscale_operator_enabled && local.tailscale_dnsconfig_effective
      error_message = "backstage_remote_clusters requires tailscale_operator_enabled and DNSConfig (enabled when tailscale_dnsconfig_enabled or t3_relay_enabled) (ADR-021)."
    }
  }
}

output "backstage_remote_reader" {
  description = "FQDN and token so other clusters' Backstage can reach this API (ADR-021). Never print."
  sensitive   = true
  value = var.backstage_remote_reader_enabled ? {
    fqdn  = "tailscale-operator${local.ts_suffix}.${var.tailnet_network_name}.ts.net"
    token = kubernetes_secret_v1.backstage_remote_reader_token[0].data["token"]
  } : null
}
