# In-cluster MagicDNS for Tailscale Ingress / egress proxies (DNSConfig).
# CoreDNS on Talos must forward ts.net to var.tailscale_nameserver_cluster_ip
# (see terraform-talos inline CoreDNS). Greenfield: apply Helm operator first
# if kubernetes_manifest fails on missing DNSConfig CRD.

resource "kubernetes_manifest" "tailscale_dnsconfig" {
  count = var.tailscale_operator_enabled && var.tailscale_dnsconfig_enabled ? 1 : 0

  manifest = {
    apiVersion = "tailscale.com/v1alpha1"
    kind       = "DNSConfig"
    metadata = {
      name = "ts-dns"
    }
    spec = {
      nameserver = {
        image = {
          repo = "tailscale/k8s-nameserver"
          tag  = var.tailscale_nameserver_image_tag
        }
        service = {
          clusterIP = var.tailscale_nameserver_cluster_ip
        }
      }
    }
  }

  depends_on = [helm_release.tailscale_operator]
}
