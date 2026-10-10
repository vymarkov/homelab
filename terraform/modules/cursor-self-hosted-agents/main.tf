# Cursor My Machines self-hosted agents (ADR-010)
# Nested module — first module under terraform/modules/

locals {
  sts_name      = "cursor-agent-${var.env}"
  deploy        = var.config.mode == "my_machines" && var.config.enabled && var.cursor_api_key != "" && var.github_pat != "" && var.github_username != ""
  replica_count = local.deploy ? (var.config.replicas_max > var.config.replicas_min ? var.config.replicas_min : var.config.replicas_min) : 0
  enable_hpa    = local.deploy && var.config.replicas_max > var.config.replicas_min
  pvc           = var.config.pvc != null ? var.config.pvc : { size = "50Gi", storage_class = "local-path" }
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
      condition     = var.config.replicas_max >= 1
      error_message = "var.config.replicas_max must be >= 1 so the highest ordinal is not negative."
    }
    precondition {
      condition     = length("cursor-agent-${var.env}-${var.config.replicas_max - 1}") <= 63
      error_message = "The pod name cursor-agent-${var.env}-${var.config.replicas_max - 1} must be at most 63 characters."
    }
  }

  metadata {
    name      = local.sts_name
    namespace = kubernetes_namespace_v1.cursor_agents[0].metadata[0].name
  }

  spec {
    service_name = local.sts_name

    replicas = local.enable_hpa ? null : local.replica_count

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
      }

      spec {
        termination_grace_period_seconds = 60

        # Run as `node` (uid/gid 1000 in the devcontainer image), not root.
        # Single-user Nix (/nix) and the Devbox project profile (.devbox/) in
        # this image are owned by `node`; if this Pod ran as root instead,
        # root would create root-owned paths there that `node` (e.g. a Coder
        # workspace using the same image) could never write to again
        # (EACCES) — reproduced on a devcontainer pod during PR review.
        #
        # This does NOT break dockerd: docker-init.sh (the command below,
        # from the docker-in-docker Feature) already supports being invoked
        # as a non-root user — see its `sudo_if`/`id -u -ne 0` branches in
        # /usr/local/share/docker-init.sh. It `sudo`s just the dockerd/
        # containerd startup itself, then `exec`s the given args (start.sh,
        # and ultimately `cursor-agent worker start`) as the uid it was
        # invoked with. `node` already has passwordless root sudo
        # (`node ALL=(root) NOPASSWD:ALL`, from the upstream devcontainer
        # base image) and is in the `docker` group (the socket is
        # root:docker 0660), so it can both bootstrap and then talk to
        # dockerd without further changes. `privileged = true` below grants
        # the container's Linux capabilities regardless of UID, so DinD
        # itself is unaffected by not running as uid 0.
        #
        # No fs_group here: the `local-path` StorageClass provisions
        # hostPath-backed PVs, and kubelet's fsGroup volume-ownership pass
        # does not apply to hostPath volumes at all (it's a no-op, not just
        # ineffective) — setting it would be misleading. Pre-existing
        # root-owned content on the two git-managed subPaths (`workspace/`,
        # `dotfiles/`) is instead fixed by the `fix-workspace-ownership`
        # init container below, which runs once per Pod start.
        security_context {
          run_as_user  = 1000
          run_as_group = 1000
        }

        # local-path (hostPath) PVCs are not touched by fsGroup (see above),
        # so `workspace/` and `dotfiles/` subPaths from Pods that ran under
        # the old root-default stay root-owned. Without this, `node`'s
        # `git`/`stow` calls in start.sh would hit EACCES and `set -e` would
        # crash-loop the Pod. Chown only those two subPaths as root, before
        # the main container (which runs as `node`) starts — never
        # `docker/`/`containerd/`, which dockerd manages and must keep
        # owning as root. Reuses the already-pulled worker image rather than
        # adding a second image to fetch.
        init_container {
          name  = "fix-workspace-ownership"
          image = var.config.image

          command = ["/bin/sh", "-c", "chown -R 1000:1000 /workspace-init /dotfiles-init"]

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

# HPA when max > min
resource "kubernetes_horizontal_pod_autoscaler_v1" "cursor_agent" {
  count = local.enable_hpa ? 1 : 0

  metadata {
    name      = local.sts_name
    namespace = kubernetes_namespace_v1.cursor_agents[0].metadata[0].name
  }

  spec {
    min_replicas = var.config.replicas_min
    max_replicas = var.config.replicas_max

    target_cpu_utilization_percentage = 80

    scale_target_ref {
      api_version = "apps/v1"
      kind        = "StatefulSet"
      name        = kubernetes_stateful_set_v1.cursor_agent[0].metadata[0].name
    }
  }
}
