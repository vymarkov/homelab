locals {
  # MagicDNS: "argocd" (prod) or "argocd-sandbox" (sandbox)
  ts_suffix = var.env == "prod" ? "" : "-${var.env}"

  # Hairpin: pods resolve Ingress MagicDNS to the in-cluster proxy pod IP
  # (requires DNSConfig + CoreDNS ts.net stub). See docs/coder-platform.md.
  tailscale_ingress_annotations = {
    "tailscale.com/experimental-forward-cluster-traffic-via-ingress" = "true"
  }
}
