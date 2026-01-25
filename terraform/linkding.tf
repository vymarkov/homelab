resource "helm_release" "linkding" {
  name             = "linkding"
  repository       = "https://charts.pascaliske.dev"
  chart            = "linkding"
  namespace        = "linkding"
  create_namespace = true
}

# Cloudflared deployment to connect to Cloudflare Tunnel
resource "kubernetes_deployment_v1" "cloudflared" {
  metadata {
    name      = "cloudflared"
    namespace = "linkding"
    labels = {
      app = "cloudflared"
    }
  }

  spec {
    replicas = 1

    selector {
      match_labels = {
        app = "cloudflared"
      }
    }

    template {
      metadata {
        labels = {
          app = "cloudflared"
        }
      }

      spec {
        container {
          name  = "cloudflared"
          image = "cloudflare/cloudflared:latest"

          args = [
            "tunnel",
            "--no-autoupdate",
            "run",
            "--token",
            cloudflare_zero_trust_tunnel_cloudflared.linkding.tunnel_token
          ]

          resources {
            limits = {
              memory = "128Mi"
              cpu    = "100m"
            }
            requests = {
              memory = "64Mi"
              cpu    = "50m"
            }
          }
        }
      }
    }
  }

  depends_on = [helm_release.linkding]
}
