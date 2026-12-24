# LiteLLM public URL surface (ADR-047). Terraform owns the ConfigMap litellm-public
# (PROXY_BASE_URL and the Pocket ID endpoints) and the Tailscale Ingress. The
# workload (Deployment, Service, config.yaml ConfigMap), the CNPG database and the
# Secret litellm are Argo Applications (app-litellm*). The Pocket ID client, group
# and Secret/litellm-oidc are operator CRs (ADR-037).
#
# The litellm-helm chart is not app-template and its extraResources is not
# templated, so the app rides the local wrapper chart helm/charts/litellm
# (ADR-047 + ADR-037): its parent gets global.tsSuffix/baseDomain from the
# ApplicationSet clusterParams and templates the Pocket ID CRs with them. The
# per-cluster URLs still reach the pod through this ConfigMap (as
# forgejo-public, ADR-043). Namespace: platform-apps (ADR-019).

locals {
  litellm_ts_host = "litellm${local.ts_suffix}"
  litellm_fqdn    = "${local.litellm_ts_host}.${local.base_domain}"
  litellm_url     = "https://${local.litellm_fqdn}"
  # Chart Service name: fullnameOverride litellm.
  litellm_service = "litellm"
  litellm_port    = 4000
}

resource "kubernetes_config_map_v1" "litellm_public" {
  count = var.argocd_enabled && var.litellm_enabled ? 1 : 0

  metadata {
    name      = "litellm-public"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }

  data = {
    # Pocket ID's callback is PROXY_BASE_URL + /sso/callback, byte for byte.
    PROXY_BASE_URL                 = local.litellm_url
    GENERIC_AUTHORIZATION_ENDPOINT = "${local.pocket_id_app_url}/authorize"
    GENERIC_TOKEN_ENDPOINT         = "${local.pocket_id_app_url}/api/oidc/token"
    GENERIC_USERINFO_ENDPOINT      = "${local.pocket_id_app_url}/api/oidc/userinfo"
  }
}

# Tailscale Serve: host must match PROXY_BASE_URL; chart ingress is disabled in the Argo values.
resource "kubernetes_ingress_v1" "litellm_tailscale" {
  count = var.argocd_enabled && var.litellm_enabled && var.tailscale_operator_enabled ? 1 : 0

  metadata {
    name        = "litellm"
    namespace   = kubernetes_namespace_v1.platform_apps.metadata[0].name
    annotations = merge(local.tailscale_ingress_annotations, local.homepage_annotations["litellm"])
  }

  spec {
    ingress_class_name = "tailscale"

    tls {
      hosts = [local.litellm_ts_host]
    }

    rule {
      http {
        path {
          path      = "/"
          path_type = "Prefix"
          backend {
            service {
              name = local.litellm_service
              port {
                number = local.litellm_port
              }
            }
          }
        }
      }
    }
  }

  depends_on = [kubernetes_config_map_v1.litellm_public]
}
