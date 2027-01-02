# Cursor My Machines self-hosted agents (ADR-010)
# Nested module — first module under terraform/modules/

locals {
  sts_name          = "cursor-agent-${var.env}"
  deploy            = var.config.mode == "my_machines" && var.config.enabled && var.cursor_api_key != "" && var.github_pat != "" && var.github_username != ""
  extra_env_enabled = local.deploy && length(var.config.extra_env) > 0
  extra_env_hash    = local.extra_env_enabled && var.config.extra_env_restart_on_change ? sha256(jsonencode(var.config.extra_env)) : null
  replica_count     = local.deploy ? var.config.replicas : 0
  pvc               = var.config.pvc != null ? var.config.pvc : { size = "50Gi", storage_class = "local-path" }
  # Plain JSON: kubernetes_secret_v1.data base64-encodes values for the API.
  github_dockerconfigjson = jsonencode({
    auths = {
      "ghcr.io" = {
        username = var.github_username
        password = var.github_pat
        auth     = base64encode("${var.github_username}:${var.github_pat}")
      }
    }
  })
}

# Namespace with privileged PSA
resource "kubernetes_namespace_v1" "cursor_agents" {
  count = local.deploy ? 1 : 0

  metadata {
    name = var.config.namespace
    labels = {
      "pod-security.kubernetes.io/enforce" = "privileged"
      "pod-security.kubernetes.io/audit"   = "privileged"
      "pod-security.kubernetes.io/warn"    = "privileged"
    }
  }
}

# Secret for Cursor API key and runtime git PAT
resource "kubernetes_secret_v1" "cursor_credentials" {
  count = local.deploy ? 1 : 0

  metadata {
    name      = "cursor-credentials"
    namespace = kubernetes_namespace_v1.cursor_agents[0].metadata[0].name
  }

  data = {
    CURSOR_API_KEY = var.cursor_api_key
    GIT_PAT        = var.github_pat
  }
}

resource "kubernetes_secret_v1" "cursor_extra_env" {
  count = local.extra_env_enabled ? 1 : 0

  metadata {
    name      = "cursor-extra-env"
    namespace = kubernetes_namespace_v1.cursor_agents[0].metadata[0].name
  }

  data = var.config.extra_env
}

# GHCR pull Secret (kubernetes.io/dockerconfigjson)
resource "kubernetes_secret_v1" "ghcr_pull_secret" {
  count = local.deploy ? 1 : 0

  metadata {
    name      = "ghcr-pull-secret"
    namespace = kubernetes_namespace_v1.cursor_agents[0].metadata[0].name
  }

  data = {
    ".dockerconfigjson" = local.github_dockerconfigjson
  }

  type = "kubernetes.io/dockerconfigjson"
}

# Start script ConfigMap
resource "kubernetes_config_map_v1" "cursor_start_script" {
  count = local.deploy ? 1 : 0

  metadata {
    name      = "cursor-start-script"
    namespace = kubernetes_namespace_v1.cursor_agents[0].metadata[0].name
  }

  binary_data = {
    "start.sh" = filebase64("${path.module}/start.sh")
  }
}

# StatefulSet with DinD
resource "kubernetes_stateful_set_v1" "cursor_agent" {
  count = local.deploy ? 1 : 0

  # Large GHCR image + DinD/agent probes; do not block apply on Ready.
  wait_for_rollout = false

  lifecycle {
    precondition {
      condition     = var.config.replicas >= 0 && floor(var.config.replicas) == var.config.replicas
      error_message = "var.config.replicas must be a whole number >= 0 (0 pauses the workers and keeps their PVCs)."
    }
    precondition {
      condition     = length("cursor-agent-${var.env}-${max(var.config.replicas - 1, 0)}") <= 63
      error_message = "The pod name cursor-agent-${var.env}-${max(var.config.replicas - 1, 0)} must be at most 63 characters."
    }
  }

  metadata {
    name      = local.sts_name
    namespace = kubernetes_namespace_v1.cursor_agents[0].metadata[0].name
  }

  spec {
    service_name = local.sts_name

    replicas = local.replica_count

    selector {
      match_labels = {
        app = local.sts_name
      }
    }

    template {
      metadata {
        labels = {
          app = local.sts_name
        }

        annotations = local.extra_env_hash != null ? {
          "cursor.homelab/extra-env-hash" = local.extra_env_hash
        } : null
      }

      spec {
        termination_grace_period_seconds = 60

        # Run as uid 1000. PVC subPaths are created as root; the init
        # container chowns workspace/, dotfiles/, and cursor/ (~/.cursor).
        security_context {
          run_as_user  = 1000
          run_as_group = 1000
        }

        # Chown PVC subPaths used by uid 1000. /home/node/.cursor is not
        # writable on the image rootfs (cursor-agent feature leaves it
        # root:root); it must be a PVC subPath so this chown applies.
        init_container {
          name  = "fix-workspace-ownership"
          image = var.config.image

          command = ["/bin/sh", "-c", "mkdir -p /workspace-init /dotfiles-init /cursor-init && chown -R 1000:1000 /workspace-init /dotfiles-init /cursor-init"]

          security_context {
            run_as_user  = 0
            run_as_group = 0
          }

          volume_mount {
            name       = "workspace"
            mount_path = "/workspace-init"
            sub_path   = "workspace"
          }

          volume_mount {
            name       = "workspace"
            mount_path = "/dotfiles-init"
            sub_path   = "dotfiles"
          }

          volume_mount {
            name       = "workspace"
            mount_path = "/cursor-init"
            sub_path   = "cursor"
          }
        }

        container {
          name  = "cursor-agent"
          image = var.config.image

          command = ["/usr/local/share/docker-init.sh"]

          # bash: ConfigMap subPath mounts are not always executable even with default_mode.
          args = ["/bin/bash", "/workspace/start.sh"]

          security_context {
            privileged = true
          }

          env {
            name  = "CURSOR_API_KEY"
            value = var.cursor_api_key
          }

          env {
            name  = "GIT_PAT"
            value = var.github_pat
          }

          env {
            name  = "WORKER_DIR"
            value = "/workspace"
          }

          env {
            name  = "HOME"
            value = "/home/node"
          }

          env {
            name  = "WORKER_DIR_URL"
            value = var.config.workspace_repo_url
          }

          # Empty skips dotfiles in start.sh (no owner default in the module).
          env {
            name  = "DOTFILES_URL"
            value = var.config.dotfiles_repo_url
          }

          dynamic "env_from" {
            for_each = local.extra_env_enabled ? [1] : []
            content {
              secret_ref {
                name = kubernetes_secret_v1.cursor_extra_env[0].metadata[0].name
              }
            }
          }

          port {
            name           = "docker-api"
            container_port = 2376
            protocol       = "TCP"
          }

          liveness_probe {
            exec {
              command = [
                "sh",
                "-c",
                "docker info &>/dev/null && pgrep -f 'cursor-agent worker' &>/dev/null"
              ]
            }

            initial_delay_seconds = 30
            period_seconds        = 30
            timeout_seconds       = 10
            failure_threshold     = 5
          }

          readiness_probe {
            exec {
              command = [
                "sh",
                "-c",
                "docker info &>/dev/null && pgrep -f 'cursor-agent worker' &>/dev/null"
              ]
            }

            initial_delay_seconds = 10
            period_seconds        = 10
            timeout_seconds       = 5
            failure_threshold     = 3
          }

          startup_probe {
            exec {
              command = [
                "sh",
                "-c",
                "docker info &>/dev/null && pgrep -f 'cursor-agent worker' &>/dev/null"
              ]
            }

            initial_delay_seconds = 5
            period_seconds        = 5
            timeout_seconds       = 5
            failure_threshold     = 30
          }

          volume_mount {
            name       = "workspace"
            mount_path = "/workspace"
            sub_path   = "workspace"
          }

          volume_mount {
            name       = "workspace"
            mount_path = "/dotfiles"
            sub_path   = "dotfiles"
          }

          volume_mount {
            name       = "workspace"
            mount_path = "/home/node/.cursor"
            sub_path   = "cursor"
          }

          volume_mount {
            name       = "workspace"
            mount_path = "/var/lib/docker"
            sub_path   = "docker"
          }

          volume_mount {
            name       = "workspace"
            mount_path = "/var/lib/containerd"
            sub_path   = "containerd"
          }

          volume_mount {
            name       = "start-script"
            mount_path = "/workspace/start.sh"
            sub_path   = "start.sh"
            read_only  = true
          }

          resources {
            requests = {
              cpu    = "500m"
              memory = "1Gi"
            }

            limits = {
              cpu    = "2"
              memory = "4Gi"
            }
          }
        }

        volume {
          name = "start-script"

          config_map {
            name         = kubernetes_config_map_v1.cursor_start_script[0].metadata[0].name
            default_mode = "0755"
          }
        }

        image_pull_secrets {
          name = kubernetes_secret_v1.ghcr_pull_secret[0].metadata[0].name
        }
      }
    }

    volume_claim_template {
      metadata {
        name = "workspace"
      }

      spec {
        access_modes = ["ReadWriteOnce"]

        storage_class_name = local.pvc.storage_class

        resources {
          requests = {
            storage = local.pvc.size
          }
        }
      }
    }
  }
}

# ADR-060 service binding for the agent Pods; off until the root module's
# pod_resource_policy_bindings contains "cursor-agent".
locals {
  resource_policy_binding = {
    apiVersion = "admissionregistration.k8s.io/v1"
    kind       = "ValidatingAdmissionPolicyBinding"
    metadata = {
      name = "require-pod-resources-cursor-agent"
    }
    spec = {
      policyName        = "require-pod-resources"
      validationActions = ["Deny"]
      matchResources = {
        namespaceSelector = {
          matchLabels = { "kubernetes.io/metadata.name" = var.config.namespace }
        }
        objectSelector = {
          matchLabels = { app = local.sts_name }
        }
      }
    }
  }
}

resource "kubernetes_manifest" "resource_policy_binding" {
  count = local.deploy && var.resource_policy_binding ? 1 : 0

  manifest = local.resource_policy_binding

  depends_on = [kubernetes_namespace_v1.cursor_agents]
}
