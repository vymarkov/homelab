# ArgoCD deployment using Helm
# GitOps continuous delivery tool for Kubernetes
# UI accessible via Tailscale private network

locals {
  # ADR-034 phase 2: code repo revision for root + ApplicationSets. Empty means
  # HEAD, never an empty targetRevision.
  argocd_code_revision_effective = var.argocd_code_revision == "" ? "HEAD" : var.argocd_code_revision

  argocd_url = "https://argocd${local.ts_suffix}.${local.base_domain}"

  # Direct Pocket ID OIDC (ADR-012), always on: Pocket ID is part of the
  # platform (ADR-037). The client secret is Secret argocd-oidc, written by
  # pocket-id-operator; Argo CD reads it itself. Until it exists SSO fails and
  # the local admin login stays the way in.
  argocd_oidc_config = var.argocd_enabled ? trimspace(<<-EOT
    name: Pocket ID
    issuer: ${local.pocket_id_app_url}
    clientID: argocd
    clientSecret: $argocd-oidc:client_secret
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

  # OIDC clients in helm/charts/pocket-id-clients (ADR-037): only the apps whose
  # own chart cannot carry the CR (Argo CD is a Terraform release, Homepage is
  # plain manifests, LiteLLM's extraResources has no tpl, Hermes comes from the
  # roster ApplicationSet). The others keep their CR in their own values. Each
  # follows the app's own flag (issue #109); Pocket ID exists only with Argo CD.
  # ApplicationSet value pocketIdClients.
  pocketid_clients = var.argocd_enabled ? compact([
    "argocd",
    "homepage",
    var.litellm_enabled ? "litellm" : "",
    var.hermes_agent_enabled ? "hermes" : "",
  ]) : []

  # Cluster parameters for the ApplicationSets (ADR-035): the same base_domain +
  # ts_suffix Terraform uses for its own hostnames, plus the ADR-036 public-edge
  # keys (terraform/cloudflare.tf; "false" / "" without a Cloudflare token). Git keeps empty
  # defaults in argocd/bootstrap/*.yaml; these JSON6902 patches replace them.
  # replace fails the kustomize build if a generator path moves; a missing
  # leaf key is added silently, so check-homepage-appset.sh asserts the Git keys.
  # Code repo (ADR-034 phase 2): argocd_github_repo_url + argocd_code_revision
  # replace the Git defaults in every generator and in the list element
  # (scripts/check-argocd-code-repo.sh asserts the paths).
  # Per-app source override (argocd_app_source_overrides): one extra list
  # generator in the merge; its elements merge by name and replace the
  # directory source of that app (templatePatch sourceRepoUrl/sourceRevision).
  argocd_app_source_override_ops = length(var.argocd_app_source_overrides) == 0 ? [] : [
    {
      op   = "add"
      path = "/spec/generators/0/merge/generators/-"
      value = {
        list = {
          elements = [
            for name, o in var.argocd_app_source_overrides : {
              name           = name
              sourceRepoUrl  = o.repo_url
              sourceRevision = o.revision
              sourcePath     = o.path
            }
          ]
        }
      }
    },
  ]

  # Per-cluster opt-in (argocd_app_enable_overrides, ADR-038): one more list
  # generator in the merge whose elements set enabled "true" by name.
  # t3_relay_enabled turns app-t3-relay on itself (ADR-039); the consumer's own
  # set is kept.
  argocd_app_enable_overrides = setunion(var.argocd_app_enable_overrides, var.t3_relay_enabled ? ["app-t3-relay"] : [])
  argocd_app_enable_override_ops = length(local.argocd_app_enable_overrides) == 0 ? [] : [
    {
      op   = "add"
      path = "/spec/generators/0/merge/generators/-"
      value = {
        list = {
          elements = [for name in sort(tolist(local.argocd_app_enable_overrides)) : { name = name, enabled = "true" }]
        }
      }
    },
  ]

  # Consumer overlay values (ADR-040): helm apps named in argocd_overlay_apps
  # get a third `ref: overlay` source. One more list generator in the merge,
  # same shape as the enable overrides; nothing when the feature is off.
  argocd_overlay_active             = length(var.argocd_overlay_apps) > 0 && var.argocd_overlay_repo_url != ""
  argocd_overlay_revision_effective = var.argocd_overlay_revision == "" ? "HEAD" : var.argocd_overlay_revision
  # repo-overlay Secret: the code repo token is GitHub-only, so it is sent only
  # to a GitHub HTTPS URL, and not twice for the code repo itself.
  argocd_overlay_repo_secret_enabled = (var.argocd_enabled && length(var.argocd_github_token) > 0 && local.argocd_overlay_active
    && startswith(lower(var.argocd_overlay_repo_url), "https://github.com/")
  && trimsuffix(lower(var.argocd_overlay_repo_url), ".git") != trimsuffix(lower(var.argocd_github_repo_url), ".git"))
  argocd_overlay_ops = local.argocd_overlay_active ? [
    {
      op   = "add"
      path = "/spec/generators/0/merge/generators/-"
      value = {
        list = {
          elements = [for name in sort(tolist(var.argocd_overlay_apps)) : { name = name, overlayValues = "true" }]
        }
      }
    },
  ] : []

  eso_sops_gitops_enabled = var.external_secrets_enabled && var.eso_sops_provider_enabled
  eso_sops_root_kustomize_patches = local.eso_sops_gitops_enabled ? [
    {
      target = { group = "external-secrets.io", version = "v1", kind = "SecretStore", name = "eso-sops" }
      patch = yamlencode([
        {
          op    = "replace"
          path  = "/spec/provider/webhook/caBundle"
          value = base64encode(local.eso_sops_ca_bundle_pem)
        },
      ])
    },
    {
      target = { group = "eso-sops-provider.vymarkov.github.io", version = "v1alpha1", kind = "ClusterGitRepository", name = "secrets-repo" }
      patch = yamlencode(concat(
        [
          {
            op    = "replace"
            path  = "/spec/url"
            value = var.secrets_repo_clone_url
          },
        ],
        var.secrets_repo_branch == "" ? [] : [
          {
            op    = "replace"
            path  = "/spec/branch"
            value = var.secrets_repo_branch
          },
        ],
        var.secrets_repo_path == "" ? [] : [
          {
            op    = "add"
            path  = "/spec/path"
            value = var.secrets_repo_path
          },
        ],
      ))
    },
  ] : []

  argocd_root_kustomize_patches = concat([
    {
      target = { group = "argoproj.io", kind = "ApplicationSet", name = "homelab" }
      patch = yamlencode(concat([
        {
          op   = "replace"
          path = "/spec/generators/0/merge/generators/0/git/values"
          value = merge(
            {
              baseDomain   = local.base_domain
              tsSuffix     = local.ts_suffix
              codeRepoUrl  = var.argocd_github_repo_url
              codeRevision = local.argocd_code_revision_effective
              # ADR-040: always present (this patch replaces the whole map and
              # the template runs with missingkey=error).
              overlayRepoUrl  = var.argocd_overlay_repo_url
              overlayRevision = local.argocd_overlay_revision_effective
              overlayPath     = trim(var.argocd_overlay_path, "/")
              # ADR-052: `secretsBackend=eso` selects the ExternalSecret paths;
              # `esoSopsCutover` only adds the release-N orphan prune options.
              secretsBackend = local.eso_sops_gitops_enabled ? "eso" : "sops"
              esoSopsCutover = var.eso_sops_cutover ? "true" : "false"
              # ADR-037: comma-separated client keys for platform-pocket-id-clients,
              # and whether every client CR may mint a client secret ("false"
              # only while adopting the secrets an older module created).
              pocketIdClients           = join(",", local.pocketid_clients)
              pocketIdStoreClientSecret = var.pocketid_adopt_existing_secrets ? "false" : "true"
            },
            local.cloudflare_public_values,
          )
        },
        {
          op    = "replace"
          path  = "/spec/generators/0/merge/generators/0/git/repoURL"
          value = var.argocd_github_repo_url
        },
        {
          op    = "replace"
          path  = "/spec/generators/0/merge/generators/0/git/revision"
          value = local.argocd_code_revision_effective
        },
        {
          op    = "replace"
          path  = "/spec/generators/0/merge/generators/1/git/repoURL"
          value = var.argocd_github_repo_url
        },
        {
          op    = "replace"
          path  = "/spec/generators/0/merge/generators/1/git/revision"
          value = local.argocd_code_revision_effective
        },
      ], local.argocd_app_source_override_ops, local.argocd_app_enable_override_ops, local.argocd_overlay_ops))
    },
    {
      target = { group = "argoproj.io", kind = "ApplicationSet", name = "hermes-roster" }
      patch = yamlencode([
        {
          op    = "replace"
          path  = "/spec/generators/0/matrix/generators/1/list/elements/0/baseDomain"
          value = local.base_domain
        },
        {
          op    = "replace"
          path  = "/spec/generators/0/matrix/generators/1/list/elements/0/tsSuffix"
          value = local.ts_suffix
        },
        {
          op    = "replace"
          path  = "/spec/generators/0/matrix/generators/1/list/elements/0/mcpGatewayUrl"
          value = var.hermes_mcp_gateway_url
        },
        {
          op    = "replace"
          path  = "/spec/generators/0/matrix/generators/0/git/repoURL"
          value = var.argocd_github_repo_url
        },
        {
          op    = "replace"
          path  = "/spec/generators/0/matrix/generators/0/git/revision"
          value = local.argocd_code_revision_effective
        },
        {
          op    = "replace"
          path  = "/spec/generators/0/matrix/generators/1/list/elements/0/codeRepoUrl"
          value = var.argocd_github_repo_url
        },
        {
          op    = "replace"
          path  = "/spec/generators/0/matrix/generators/1/list/elements/0/codeRevision"
          value = local.argocd_code_revision_effective
        },
      ])
    },
  ], local.eso_sops_root_kustomize_patches)

  # root-app.yaml is the source; Terraform adds the cluster-parameter patches
  # (every profile) and, off prod, swaps spec.source.path to the profile dir.
  # ADR-052: both ESO flags on selects the *-eso kustomize path so SecretStores
  # and ClusterGitRepository sync with root.
  argocd_root_app_file         = yamldecode(file("${path.module}/../argocd/root-app.yaml"))
  argocd_root_source_path_base = var.argocd_features_profile == "prod" ? local.argocd_root_app_file.spec.source.path : "argocd/profiles/${var.argocd_features_profile}"
  argocd_root_app = merge(local.argocd_root_app_file, {
    spec = merge(local.argocd_root_app_file.spec, {
      source = merge(local.argocd_root_app_file.spec.source, {
        repoURL        = var.argocd_github_repo_url
        targetRevision = local.argocd_code_revision_effective
        path           = local.eso_sops_gitops_enabled ? "${local.argocd_root_source_path_base}-eso" : local.argocd_root_source_path_base
        kustomize      = { patches = local.argocd_root_kustomize_patches }
      })
    })
  })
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
      secret = {
        argocdServerAdminPassword = sensitive(terraform_data.argocd_admin_password_hash[0].output)
      }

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
  }), file("${path.module}/helm-values/argocd-resources.yaml")]

  depends_on = [
    helm_release.tailscale_operator,
    terraform_data.argocd_admin_password_hash,
  ]
}

# The chart creates this namespace, so only the label is managed here (as
# kubernetes_labels.tailscale_system_psa). After the release: resources first (ADR-060).
resource "kubernetes_labels" "argocd_resource_policy" {
  count = var.argocd_enabled ? 1 : 0

  api_version = "v1"
  kind        = "Namespace"
  metadata {
    name = "argocd"
  }
  labels = {
    "resource-policy" = "enforce-resources"
  }

  depends_on = [helm_release.argocd]
}

# Private clone credentials for Application/ApplicationSet sources, any Git
# host over HTTPS. Set argocd_github_token via sops in the deployment tfvars
# (private homelab-infra repo) (GitHub classic repo scope or fine-grained
# Contents: Read; a read token on other hosts) and argocd_repo_username if the
# host wants a specific name. Empty token skips this Secret.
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
    username = var.argocd_repo_username
    password = var.argocd_github_token
  }

  depends_on = [helm_release.argocd]
}

# Clone credentials for the consumer overlay repo (ADR-040): only for a GitHub
# HTTPS URL (local.argocd_overlay_repo_secret_enabled). Consumers on another
# host, with SSH or a GitHub App, create their own repository Secret.
resource "kubernetes_secret_v1" "argocd_repo_overlay" {
  count = local.argocd_overlay_repo_secret_enabled ? 1 : 0

  metadata {
    name      = "repo-overlay"
    namespace = "argocd"
    labels = {
      "argocd.argoproj.io/secret-type" = "repository"
    }
  }

  data = {
    type     = "git"
    url      = var.argocd_overlay_repo_url
    username = "x-access-token"
    password = var.argocd_github_token
  }

  depends_on = [helm_release.argocd]
}

# Root Application → ApplicationSet (argocd/bootstrap). YAML source of truth:
# argocd/root-app.yaml. kubernetes_manifest needs Application CRDs at plan time —
# on greenfield, apply Helm first (-target or argocd_root_app_enabled=false), then full apply.
# Terraform adds spec.source.kustomize.patches (base_domain + ts_suffix, ADR-035)
# on every profile; non-prod also changes spec.source.path.
resource "kubernetes_manifest" "argocd_root" {
  count = var.argocd_enabled && var.argocd_root_app_enabled ? 1 : 0

  manifest = local.argocd_root_app

  depends_on = [
    helm_release.argocd,
    helm_release.external_secrets,
    helm_release.eso_sops_provider,
    kubernetes_secret_v1.argocd_repo_homelab,
    kubernetes_secret_v1.verdaccio_s3,
    kubernetes_secret_v1.verdaccio_htpasswd,
    kubernetes_config_map_v1.verdaccio_public,
  ]
}

# Tailscale Ingress for ArgoCD UI
resource "kubernetes_ingress_v1" "argocd_tailscale" {
  count = var.argocd_enabled && var.argocd_ui_enabled && var.tailscale_operator_enabled ? 1 : 0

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
