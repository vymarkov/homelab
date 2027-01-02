# NetworkPolicy for the shared namespaces, off until the CNI ADR.
# Prod (Talos + flannel) does not enforce NetworkPolicy. homelab-sandbox k3d
# creates the objects but does not attach them in iptables; do not use that
# cluster to verify deny.
# Ingress only; egress stays open. Per-app allow rules live here too and also
# need that app's flag (for example backstage_enabled).
# Exception: playwright_mcp_allow_ingress, whose app has no Terraform flag (ADR-058).
# Before turning it on, the CNI ADR must add allow rules for whatever reaches
# these pods directly: platform-system consumers in other namespaces and
# Homepage siteMonitor probes to in-cluster URLs.

resource "kubernetes_network_policy_v1" "platform_apps_default_deny_ingress" {
  count = var.network_policies_enabled ? 1 : 0

  metadata {
    name      = "default-deny-ingress"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }

  spec {
    pod_selector {}
    policy_types = ["Ingress"]
  }
}

resource "kubernetes_network_policy_v1" "platform_system_default_deny_ingress" {
  count = var.network_policies_enabled ? 1 : 0

  metadata {
    name      = "default-deny-ingress"
    namespace = kubernetes_namespace_v1.platform_system.metadata[0].name
  }

  spec {
    pod_selector {}
    policy_types = ["Ingress"]
  }
}

# Backstage is reached only through its Tailscale Ingress, whose proxy pod
# runs in tailscale-system.
resource "kubernetes_network_policy_v1" "backstage_allow_ingress" {
  count = var.network_policies_enabled && var.backstage_enabled ? 1 : 0

  metadata {
    name      = "backstage-allow-ingress"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }

  spec {
    # Pod labels of chart backstage 2.10.2 (release = Argo app name).
    pod_selector {
      match_labels = {
        "app.kubernetes.io/instance"  = "app-backstage"
        "app.kubernetes.io/component" = "backstage"
      }
    }
    policy_types = ["Ingress"]

    ingress {
      from {
        namespace_selector {
          match_labels = {
            "kubernetes.io/metadata.name" = "tailscale-system"
          }
        }
      }
      ports {
        protocol = "TCP"
        port     = local.backstage_port
      }
    }
  }
}

# OneTimeSecret is reached only through its Tailscale Ingress (chart values),
# whose proxy pod runs in tailscale-system. Valkey is a ClusterIP Service used
# in-namespace only (not selected here; no cross-namespace allow). Labels of
# chart app-template 4.6.2 (release = Argo app name, controller = ots).
resource "kubernetes_network_policy_v1" "onetimesecret_allow_ingress" {
  count = var.network_policies_enabled && var.onetimesecret_enabled ? 1 : 0

  metadata {
    name      = "onetimesecret-allow-ingress"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }

  spec {
    pod_selector {
      match_labels = {
        "app.kubernetes.io/instance"   = "app-onetimesecret"
        "app.kubernetes.io/controller" = "ots"
      }
    }
    policy_types = ["Ingress"]

    ingress {
      from {
        namespace_selector {
          match_labels = {
            "kubernetes.io/metadata.name" = "tailscale-system"
          }
        }
      }
      ports {
        protocol = "TCP"
        port     = local.onetimesecret_port
      }
    }
  }
}

# Forgejo (ADR-043) is reached only through its Tailscale Ingress, whose proxy pod
# runs in tailscale-system. Labels of the Forgejo chart (release = Argo app name).
resource "kubernetes_network_policy_v1" "forgejo_allow_ingress" {
  count = var.network_policies_enabled && var.forgejo_enabled ? 1 : 0

  metadata {
    name      = "forgejo-allow-ingress"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }

  spec {
    pod_selector {
      match_labels = {
        "app.kubernetes.io/instance" = "app-forgejo"
        "app.kubernetes.io/name"     = "forgejo"
      }
    }
    policy_types = ["Ingress"]

    ingress {
      from {
        namespace_selector {
          match_labels = {
            "kubernetes.io/metadata.name" = "tailscale-system"
          }
        }
      }
      ports {
        protocol = "TCP"
        port     = local.forgejo_port
      }
    }
  }
}

# LiteLLM (ADR-047) is reached only through its Tailscale Ingress, whose proxy pod
# runs in tailscale-system. Labels of the litellm-helm chart (release = Argo app name).
resource "kubernetes_network_policy_v1" "litellm_allow_ingress" {
  count = var.network_policies_enabled && var.litellm_enabled ? 1 : 0

  metadata {
    name      = "litellm-allow-ingress"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }

  spec {
    pod_selector {
      match_labels = {
        "app.kubernetes.io/instance" = "app-litellm"
        "app.kubernetes.io/name"     = "litellm"
      }
    }
    policy_types = ["Ingress"]

    ingress {
      from {
        namespace_selector {
          match_labels = {
            "kubernetes.io/metadata.name" = "tailscale-system"
          }
        }
      }
      ports {
        protocol = "TCP"
        port     = local.litellm_port
      }
    }
  }
}

# Playwright MCP (ADR-058) has no inbound auth and no Tailscale Ingress; LiteLLM in
# this namespace is its only intended client. No app flag in the count: the app has
# no Terraform flag. Labels of chart app-template 4.6.2 (release = Argo app name).
resource "kubernetes_network_policy_v1" "playwright_mcp_allow_ingress" {
  count = var.network_policies_enabled ? 1 : 0

  metadata {
    name      = "playwright-mcp-allow-ingress"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }

  spec {
    pod_selector {
      match_labels = {
        "app.kubernetes.io/instance" = "app-playwright-mcp"
      }
    }
    policy_types = ["Ingress"]

    ingress {
      from {
        pod_selector {
          match_labels = {
            "app.kubernetes.io/instance" = "app-litellm"
            "app.kubernetes.io/name"     = "litellm"
          }
        }
      }
      ports {
        protocol = "TCP"
        port     = 8931
      }
    }
  }
}

# Hermes leader (ADR-029) is reached only through Tailscale Ingress proxies in
# tailscale-system: dashboard 9119 and API 8642. Selector assumes release name
# hermes-leader; confirmed against helm template (pod label instance=hermes-leader).
resource "kubernetes_network_policy_v1" "hermes_leader_allow_ingress" {
  count = var.network_policies_enabled && var.hermes_agent_enabled ? 1 : 0

  metadata {
    name      = "hermes-leader-allow-ingress"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }

  spec {
    pod_selector {
      match_labels = {
        "app.kubernetes.io/instance" = "hermes-leader"
      }
    }
    policy_types = ["Ingress"]

    ingress {
      from {
        namespace_selector {
          match_labels = {
            "kubernetes.io/metadata.name" = "tailscale-system"
          }
        }
      }
      ports {
        protocol = "TCP"
        port     = local.hermes_dashboard_port
      }
      ports {
        protocol = "TCP"
        port     = local.hermes_api_port
      }
    }
  }
}
