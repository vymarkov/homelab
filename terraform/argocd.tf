# ArgoCD deployment using Helm
# GitOps continuous delivery tool for Kubernetes
# UI accessible via Tailscale private network

locals {
  argocd_url = "https://argocd${local.ts_suffix}.${var.tailnet_network_name}.ts.net"

  # Dex GitHub connector YAML (string for configs.cm["dex.config"]).
  # OAuth App is a manual prereq — GitHub/Terraform cannot create OAuth Apps (ADR-004).
  argocd_dex_config = var.argocd_dex_github_enabled ? trimspace(<<-EOT
    connectors:
    - type: github
      id: github
      name: GitHub
      config:
        clientID: ${var.argocd_dex_github_client_id}
        clientSecret: $dex.github.clientSecret
    %{if length(var.argocd_dex_github_org) > 0~}
        orgs:
        - name: ${var.argocd_dex_github_org}
    %{endif~}
  EOT
  ) : ""

  # cursor-mcp: dedicated apiKey account for Cursor MCP (docs/argocd-mcp-cursor.md).
  # Dex GitHub admins appended when configured.
  argocd_rbac_policy_csv = join("\n", concat(
    ["g, cursor-mcp, role:readonly"],
    [for u in var.argocd_dex_github_admins : "g, ${u}, role:admin"]
  ))
}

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

  # Wait for Deployments/CRDs before dependents (e.g. kubernetes_manifest root Application).
  wait    = true
  timeout = 600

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

    # Dex is bundled; leave enabled (chart default) for GitHub SSO when configured
    dex = {
      enabled = true
    }

    # Configs
    configs = {
      # Set admin password using frozen bcrypt hash (see terraform_data above)
      secret = merge(
        {
          # sensitive() keeps helm values redacted; hash itself is frozen in terraform_data
          argocdServerAdminPassword = sensitive(terraform_data.argocd_admin_password_hash[0].output)
        },
        var.argocd_dex_github_enabled ? {
          extra = {
            "dex.github.clientSecret" = var.argocd_dex_github_client_secret
          }
        } : {}
      )

      params = {
        # Server runs behind Tailscale proxy
        "server.insecure" = true
      }

      # Always set URL + cursor-mcp apiKey account (MCP token minted manually).
      cm = merge(
        {
          url                   = local.argocd_url
          "accounts.cursor-mcp" = "apiKey"
        },
        var.argocd_dex_github_enabled ? {
          "dex.config" = local.argocd_dex_config
        } : {}
      )

      # cursor-mcp always in policy.csv; Dex scopes only when GitHub SSO is on.
      rbac = merge(
        {
          "policy.csv" = local.argocd_rbac_policy_csv
        },
        var.argocd_dex_github_enabled ? {
          # Chart default scopes is [groups] only — then g,<user>,role:admin never
          # matches (GitHub login is not a Dex group). Treat preferred_username and
          # email as group-like claims so argocd_dex_github_admins entries work.
          scopes = "[groups, email, preferred_username]"
        } : {}
      )
    }
  })]

  lifecycle {
    precondition {
      condition = !var.argocd_dex_github_enabled || (
        length(var.argocd_dex_github_client_id) > 0 &&
        length(var.argocd_dex_github_client_secret) > 0 &&
        length(var.argocd_dex_github_admins) > 0
      )
      error_message = "When argocd_dex_github_enabled is true, set argocd_dex_github_client_id, argocd_dex_github_client_secret, and at least one argocd_dex_github_admins username (ADR-004)."
    }
  }

  depends_on = [
    helm_release.tailscale_operator,
    terraform_data.argocd_admin_password_hash,
  ]
}

# Private GitHub clone credentials for Application/ApplicationSet sources.
# Set argocd_github_token via sops terraform/terraform.enc.tfvars (classic repo
# scope or fine-grained Contents: Read on the repo). Empty token skips this Secret.
resource "kubernetes_secret_v1" "argocd_repo_homelab" {
  count = var.argocd_enabled && length(var.argocd_github_token) > 0 ? 1 : 0

  metadata {
    name      = "repo-k8s-homelab"
    namespace = "argocd"
    labels = {
      "argocd.argoproj.io/secret-type" = "repository"
    }
  }

  data = {
    type     = "git"
    url      = var.argocd_github_repo_url
    username = "x-access-token"
    password = var.argocd_github_token
  }

  depends_on = [helm_release.argocd]
}

# Root Application → ApplicationSet (argocd/bootstrap). YAML source of truth:
# argocd/root-app.yaml. kubernetes_manifest needs Application CRDs at plan time —
# on greenfield, apply Helm first (-target or argocd_root_app_enabled=false), then full apply.
resource "kubernetes_manifest" "argocd_root" {
  count = var.argocd_enabled && var.argocd_root_app_enabled ? 1 : 0

  manifest = yamldecode(file("${path.module}/../argocd/root-app.yaml"))

  depends_on = [
    helm_release.argocd,
    kubernetes_secret_v1.argocd_repo_homelab,
  ]
}

# Tailscale Ingress for ArgoCD UI
resource "kubernetes_ingress_v1" "argocd_tailscale" {
  count = var.argocd_enabled && var.argocd_ui_enabled ? 1 : 0

  metadata {
    name        = "argocd"
    namespace   = "argocd"
    annotations = local.tailscale_ingress_annotations
  }

  spec {
    ingress_class_name = "tailscale"

    tls {
      hosts = ["argocd${local.ts_suffix}"]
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
  value       = var.argocd_enabled && var.argocd_ui_enabled ? local.argocd_url : null
}
