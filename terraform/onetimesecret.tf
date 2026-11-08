# OneTimeSecret public URL surface (ADR-028). Terraform owns ConfigMap
# onetimesecret-config; the workload and its Tailscale Ingress (chart values)
# stay Argo Application app-onetimesecret. All of it lives in the shared
# namespace platform-apps (ADR-019, terraform/namespaces.tf), which exists
# before Argo syncs, so Secret/onetimesecret-oidc (pocketid-oidc.tf) lands
# there first. No TF Ingress.

locals {
  onetimesecret_ts_host = "onetimesecret${local.ts_suffix}"
  onetimesecret_host    = "${local.onetimesecret_ts_host}.${var.tailnet_network_name}.ts.net"
  onetimesecret_url     = "https://${local.onetimesecret_host}"
  onetimesecret_port    = 4180
}

resource "kubernetes_config_map_v1" "onetimesecret_config" {
  count = var.onetimesecret_enabled ? 1 : 0

  metadata {
    name      = "onetimesecret-config"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }

  data = {
    HOST                      = local.onetimesecret_host
    OIDC_ISSUER               = local.pocket_id_app_url
    OAUTH2_PROXY_REDIRECT_URL = "${local.onetimesecret_url}/oauth2/callback"
  }
}
