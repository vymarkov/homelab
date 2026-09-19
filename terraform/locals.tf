locals {
  # MagicDNS: "argocd" (prod) or "argocd-sandbox" (sandbox)
  ts_suffix = var.env == "prod" ? "" : "-${var.env}"
}
