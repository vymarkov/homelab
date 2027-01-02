locals {
  # MagicDNS: "argocd" (prod) or "argocd-sandbox" (sandbox)
  ts_suffix = var.env == "prod" ? "" : "-${var.env}"

  # App hostnames are <app><ts_suffix>.<base_domain> (ADR-035). Unset means
  # the Tailscale MagicDNS domain, so nothing changes at runtime.
  base_domain = coalesce(var.base_domain, "${var.tailnet_network_name}.ts.net")

  # Hairpin: pods resolve Ingress MagicDNS to the in-cluster proxy pod IP
  # (requires DNSConfig + CoreDNS ts.net stub). See docs/coder-platform.md.
  tailscale_ingress_annotations = {
    "tailscale.com/experimental-forward-cluster-traffic-via-ingress" = "true"
  }

  # ADR-013. Keys are the Tailscale Ingress names. Atuin is not here:
  # atuin_enabled stays false and the live Ingress is the app-template chart.
  homepage_annotations = {
    pocket-id = {
      "gethomepage.dev/enabled"      = "true"
      "gethomepage.dev/name"         = "Pocket ID"
      "gethomepage.dev/group"        = "Identity"
      "gethomepage.dev/icon"         = "pocket-id.png"
      "gethomepage.dev/description"  = "Lab identity provider"
      "gethomepage.dev/href"         = "https://pocket-id${local.ts_suffix}.${local.base_domain}"
      "gethomepage.dev/pod-selector" = "app.kubernetes.io/instance=platform-pocket-id"
    }
    coder = {
      "gethomepage.dev/enabled"      = "true"
      "gethomepage.dev/name"         = "Coder"
      "gethomepage.dev/group"        = "Development"
      "gethomepage.dev/icon"         = "coder.png"
      "gethomepage.dev/description"  = "Dev environments"
      "gethomepage.dev/href"         = "https://coder${local.ts_suffix}.${local.base_domain}"
      "gethomepage.dev/pod-selector" = "app.kubernetes.io/instance=platform-coder"
    }
    backstage = {
      "gethomepage.dev/enabled"      = "true"
      "gethomepage.dev/name"         = "Backstage"
      "gethomepage.dev/group"        = "Platform"
      "gethomepage.dev/icon"         = "backstage.png"
      "gethomepage.dev/description"  = "Developer portal"
      "gethomepage.dev/href"         = "https://backstage${local.ts_suffix}.${local.base_domain}"
      "gethomepage.dev/pod-selector" = "app.kubernetes.io/instance=app-backstage"
    }
    argocd = {
      "gethomepage.dev/enabled"      = "true"
      "gethomepage.dev/name"         = "Argo CD"
      "gethomepage.dev/group"        = "Platform"
      "gethomepage.dev/icon"         = "argo-cd.png"
      "gethomepage.dev/description"  = "GitOps continuous delivery"
      "gethomepage.dev/href"         = "https://argocd${local.ts_suffix}.${local.base_domain}"
      "gethomepage.dev/pod-selector" = "app.kubernetes.io/name=argocd-server"
    }
    verdaccio = {
      "gethomepage.dev/enabled"      = "true"
      "gethomepage.dev/name"         = "Verdaccio"
      "gethomepage.dev/group"        = "Development"
      "gethomepage.dev/icon"         = "npm.png"
      "gethomepage.dev/description"  = "Private npm registry"
      "gethomepage.dev/href"         = "https://verdaccio${local.ts_suffix}.${local.base_domain}"
      "gethomepage.dev/pod-selector" = "app.kubernetes.io/name=verdaccio"
    }
    vaultwarden = {
      "gethomepage.dev/enabled"      = "true"
      "gethomepage.dev/name"         = "Vaultwarden"
      "gethomepage.dev/group"        = "Security"
      "gethomepage.dev/icon"         = "vaultwarden.png"
      "gethomepage.dev/description"  = "Password manager"
      "gethomepage.dev/href"         = "https://vaultwarden${local.ts_suffix}.${local.base_domain}"
      "gethomepage.dev/pod-selector" = "app.kubernetes.io/instance=app-vaultwarden,app.kubernetes.io/controller=main"
    }
    jellyfin = {
      "gethomepage.dev/enabled"      = "true"
      "gethomepage.dev/name"         = "Jellyfin"
      "gethomepage.dev/group"        = "Media"
      "gethomepage.dev/icon"         = "jellyfin.png"
      "gethomepage.dev/description"  = "Media server"
      "gethomepage.dev/href"         = "https://jellyfin${local.ts_suffix}.${local.base_domain}"
      "gethomepage.dev/pod-selector" = "app.kubernetes.io/instance=app-jellyfin"
    }
    plex = {
      "gethomepage.dev/enabled"      = "true"
      "gethomepage.dev/name"         = "Plex"
      "gethomepage.dev/group"        = "Media"
      "gethomepage.dev/icon"         = "plex.png"
      "gethomepage.dev/description"  = "Media server for TV apps"
      "gethomepage.dev/href"         = "https://plex${local.ts_suffix}.${local.base_domain}"
      "gethomepage.dev/pod-selector" = "app.kubernetes.io/instance=app-plex"
    }
    forgejo = {
      "gethomepage.dev/enabled"      = "true"
      "gethomepage.dev/name"         = "Forgejo"
      "gethomepage.dev/group"        = "Development"
      "gethomepage.dev/icon"         = "forgejo.png"
      "gethomepage.dev/description"  = "Git forge"
      "gethomepage.dev/href"         = "https://forgejo${local.ts_suffix}.${local.base_domain}"
      "gethomepage.dev/pod-selector" = "app.kubernetes.io/instance=app-forgejo"
    }
    litellm = {
      "gethomepage.dev/enabled"      = "true"
      "gethomepage.dev/name"         = "LiteLLM"
      "gethomepage.dev/group"        = "Tools"
      "gethomepage.dev/icon"         = "mdi-robot-outline"
      "gethomepage.dev/description"  = "LLM + MCP gateway"
      "gethomepage.dev/href"         = "https://litellm${local.ts_suffix}.${local.base_domain}"
      "gethomepage.dev/pod-selector" = "app.kubernetes.io/instance=app-litellm"
    }
  }
}
