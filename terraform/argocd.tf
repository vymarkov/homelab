# ArgoCD deployment using Helm
# GitOps continuous delivery tool for Kubernetes
# UI accessible via Tailscale private network

locals {
  argocd_url = "https://argocd${local.ts_suffix}.${var.tailnet_network_name}.ts.net"

  # Direct Pocket ID OIDC (ADR-012). Empty unless Layer 3 is on.
  argocd_oidc_config = var.pocketid_oidc_enabled && var.argocd_enabled ? trimspace(<<-EOT
    name: Pocket ID
    issuer: ${local.pocket_id_app_url}
    clientID: argocd
    clientSecret: $oidc.pocketid.clientSecret
    enablePKCEAuthentication: true
    requestedScopes: ["openid", "profile", "email", "groups"]
    requestedIDTokenClaims: {"groups": {"essential": true}}
    refreshTokenThreshold: 10m
    logoutURL: "${local.pocket_id_app_url}/api/oidc/end-session?id_token_hint={{token}}&post_logout_redirect_uri={{logoutRedirectURL}}"
  EOT
  ) : ""

  # cursor-mcp: dedicated apiKey account (docs/argocd-mcp-cursor.md).
  # backstage: dedicated apiKey account for the community plugin (ADR-022).
  # role:backstage is applications get only (no logs/clusters/projects/
  # repositories/secrets/exec/sync/action). argocd-admins is Pocket ID (ADR-012).
  argocd_rbac_policy_csv = join("\n", [
    "p, role:backstage, applications, get, */*, allow",
    "g, cursor-mcp, role:readonly",
    "g, backstage, role:backstage",
    "g, argocd-admins, role:admin",
  ])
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

    dex = {
      enabled = false
    }

    # Configs
    configs = {
      # Set admin password using frozen bcrypt hash (see terraform_data above)
      secret = merge(
        {
          argocdServerAdminPassword = sensitive(terraform_data.argocd_admin_password_hash[0].output)
        },
        local.argocd_oidc_config != "" ? {
          extra = {
            "oidc.pocketid.clientSecret" = pocketid_client.argocd[0].client_secret
          }
        } : {}
      )

      params = {
        # Server runs behind Tailscale proxy
        "server.insecure" = true
      }

      # Always set URL + apiKey accounts. cursor-mcp JWT is hand-minted
      # (docs/argocd-mcp-cursor.md); backstage JWT is argocd_account_token (ADR-022).
      cm = merge(
        {
          url                   = local.argocd_url
          "accounts.cursor-mcp" = "apiKey"
          "accounts.backstage"  = "apiKey"
        },
        local.argocd_oidc_config != "" ? {
          "oidc.config" = local.argocd_oidc_config
        } : {}
      )

      rbac = {
        "policy.csv" = local.argocd_rbac_policy_csv
      }
    }
  })]

  depends_on = [
    helm_release.tailscale_operator,
    terraform_data.argocd_admin_password_hash,
  ]

  lifecycle {
    precondition {
      condition     = local.argocd_oidc_config == "" || length(pocketid_client.argocd[0].client_secret) > 0
      error_message = "Pocket ID client argocd has an empty client_secret. Delete the Pocket ID client and apply again so Terraform creates it; import leaves the secret empty and breaks Argo CD login (ADR-012)."
    }
  }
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

# Cluster profile for ApplicationSet features overlay (ADR-026).
# prod (default): root path stays argocd/bootstrap so the root Application
# object is byte-identical to today's. k3d: argocd/bootstrap/profiles/k3d.
variable "argocd_features_profile" {
  description = "ApplicationSet features overlay profile (ADR-026). prod keeps root path argocd/bootstrap; k3d uses argocd/bootstrap/profiles/k3d."
  type        = string
  default     = "prod"

  validation {
    condition     = contains(["prod", "k3d"], var.argocd_features_profile)
    error_message = "argocd_features_profile must be \"prod\" or \"k3d\"."
  }
}

locals {
  argocd_root_app         = yamldecode(file("${path.module}/../argocd/root-app.yaml"))
  argocd_root_app_profile = merge(local.argocd_root_app, {
    spec = merge(local.argocd_root_app.spec, {
      source = merge(local.argocd_root_app.spec.source, {
        path = "argocd/bootstrap/profiles/${var.argocd_features_profile}"
      })
    })
  })
}

# Root Application → ApplicationSet (argocd/bootstrap). YAML source of truth:
# argocd/root-app.yaml. kubernetes_manifest needs Application CRDs at plan time —
# on greenfield, apply Helm first (-target or argocd_root_app_enabled=false), then full apply.
# prod uses the file as-is (no Terraform diff). Non-prod only changes spec.source.path.
resource "kubernetes_manifest" "argocd_root" {
  count = var.argocd_enabled && var.argocd_root_app_enabled ? 1 : 0

  manifest = var.argocd_features_profile == "prod" ? local.argocd_root_app : local.argocd_root_app_profile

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
    annotations = merge(local.tailscale_ingress_annotations, local.homepage_annotations["argocd"])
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
