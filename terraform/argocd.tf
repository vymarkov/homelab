# ArgoCD deployment using Helm
# GitOps continuous delivery tool for Kubernetes
# UI accessible via Tailscale private network

# Namespace for Argo CD backup/restore resources (so DR can run without Helm creating it)
resource "kubernetes_namespace_v1" "argocd_backup" {
  count = var.argocd_enabled || (var.argocd_backup_enabled && var.argocd_restore_from_backup) ? 1 : 0

  metadata {
    name = local.argocd_backup_namespace
  }
}

# Generate secure password for ArgoCD admin user
resource "random_password" "argocd_admin" {
  count = var.argocd_enabled ? 1 : 0

  length  = 32
  special = false
}

# Freeze bcrypt hash: bcrypt() re-salts every plan and would churn helm values.
# Regenerate only when random_password.argocd_admin is replaced.
resource "terraform_data" "argocd_admin_password_hash" {
  count = var.argocd_enabled ? 1 : 0

  triggers_replace = [
    random_password.argocd_admin[0].id,
  ]

  input = bcrypt(random_password.argocd_admin[0].result)

  lifecycle {
    ignore_changes = [input]
  }
}

# ArgoCD Helm release
resource "helm_release" "argocd" {
  count = var.argocd_enabled ? 1 : 0

  name             = "argocd"
  repository       = "https://argoproj.github.io/argo-helm"
  chart            = "argo-cd"
  version          = "9.3.7"
  namespace        = "argocd"
  create_namespace = true

  # Use values for cleaner configuration
  values = [yamlencode({
    # Global settings
    global = {
      # Single replica for homelab
      revisionHistoryLimit = 3
    }

    # Server configuration
    server = {
      # Run in insecure mode - TLS terminated at Tailscale ingress
      extraArgs = ["--insecure"]

      service = {
        type = "ClusterIP"
      }
    }

    # Controller settings - single replica for homelab
    controller = {
      replicas = 1
    }

    # Redis - use built-in Redis
    redis = {
      enabled = true
    }

    # Disable HA for homelab
    redis-ha = {
      enabled = false
    }

    # Application controller
    applicationSet = {
      replicas = 1
    }

    # Configs
    configs = {
      # Set admin password using frozen bcrypt hash (see terraform_data above)
      secret = {
        # sensitive() keeps helm values redacted; hash itself is frozen in terraform_data
        argocdServerAdminPassword = sensitive(terraform_data.argocd_admin_password_hash[0].output)
      }

      params = {
        # Server runs behind Tailscale proxy
        "server.insecure" = true
      }
    }
  })]

  depends_on = [
    helm_release.tailscale_operator,
    terraform_data.argocd_admin_password_hash,
  ]
}

# Tailscale Ingress for ArgoCD UI
resource "kubernetes_ingress_v1" "argocd_tailscale" {
  count = var.argocd_enabled && var.argocd_ui_enabled ? 1 : 0

  metadata {
    name      = "argocd"
    namespace = "argocd"
  }

  spec {
    ingress_class_name = "tailscale"

    tls {
      hosts = ["argocd"]
    }

    rule {
      http {
        path {
          path      = "/"
          path_type = "Prefix"
          backend {
            service {
              name = "argocd-server"
              port {
                number = 80
              }
            }
          }
        }
      }
    }
  }

  depends_on = [helm_release.argocd]
}

# Outputs
output "argocd_admin_password" {
  description = "Password for the ArgoCD admin user"
  value       = var.argocd_enabled ? random_password.argocd_admin[0].result : null
  sensitive   = true
}

output "argocd_url" {
  description = "ArgoCD UI URL (via Tailscale)"
  value       = var.argocd_enabled && var.argocd_ui_enabled ? "https://argocd.${var.tailnet_network_name}.ts.net" : null
}
