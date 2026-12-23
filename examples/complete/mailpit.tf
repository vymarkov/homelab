# ADR-023: k3d-only Mailpit (SMTP catcher) + Pocket ID SMTP ConfigMap.
# Never add these resources to terraform/ (prod).
# Namespaces come from module.k8s outputs so apply waits on the real objects.

locals {
  mailpit_namespace     = module.k8s.platform_system_namespace
  mailpit_name          = "mailpit"
  pocket_id_namespace   = module.k8s.pocket_id_namespace
  vaultwarden_namespace = module.k8s.vaultwarden_namespace
  mailpit_smtp_port     = 1025
  mailpit_http_port     = 8025
  mailpit_image         = "axllent/mailpit:v1.32.0@sha256:0790692be935ea4420d085694f7985b1f692ca6a8771ab0e0bd8ba75ac180498"
  mailpit_smtp_host     = "${local.mailpit_name}.${local.mailpit_namespace}.svc.cluster.local"
}

resource "kubernetes_service_account_v1" "mailpit" {
  count = var.mailpit_enabled ? 1 : 0

  metadata {
    name      = local.mailpit_name
    namespace = local.mailpit_namespace
  }

  automount_service_account_token = false
}

resource "kubernetes_deployment_v1" "mailpit" {
  count = var.mailpit_enabled ? 1 : 0

  metadata {
    name      = local.mailpit_name
    namespace = local.mailpit_namespace
    labels = {
      app = local.mailpit_name
    }
  }

  spec {
    replicas = 1

    selector {
      match_labels = {
        app = local.mailpit_name
      }
    }

    template {
      metadata {
        labels = {
          app = local.mailpit_name
        }
      }

      spec {
        service_account_name            = kubernetes_service_account_v1.mailpit[0].metadata[0].name
        automount_service_account_token = false

        container {
          name  = local.mailpit_name
          image = local.mailpit_image

          env {
            name  = "MP_MAX_MESSAGES"
            value = "50"
          }

          env {
            name  = "MP_DATA"
            value = "/tmp"
          }

          port {
            name           = "smtp"
            container_port = local.mailpit_smtp_port
            protocol       = "TCP"
          }

          port {
            name           = "http"
            container_port = local.mailpit_http_port
            protocol       = "TCP"
          }

          readiness_probe {
            exec {
              command = ["/mailpit", "readyz"]
            }
            initial_delay_seconds = 2
            period_seconds        = 5
          }

          liveness_probe {
            exec {
              command = ["/mailpit", "readyz"]
            }
            period_seconds = 15
          }

          resources {
            requests = {
              cpu    = "10m"
              memory = "32Mi"
            }
            limits = {
              cpu    = "200m"
              memory = "128Mi"
            }
          }

          security_context {
            allow_privilege_escalation = false
            read_only_root_filesystem  = false
            run_as_non_root            = true
            run_as_user                = 65534
            run_as_group               = 65534
          }
        }
      }
    }
  }
}

resource "kubernetes_service_v1" "mailpit" {
  count = var.mailpit_enabled ? 1 : 0

  metadata {
    name      = local.mailpit_name
    namespace = local.mailpit_namespace
    labels = {
      app = local.mailpit_name
    }
  }

  spec {
    type = "ClusterIP"

    selector = {
      app = local.mailpit_name
    }

    port {
      name        = "smtp"
      port        = local.mailpit_smtp_port
      target_port = local.mailpit_smtp_port
      protocol    = "TCP"
    }

    port {
      name        = "http"
      port        = local.mailpit_http_port
      target_port = local.mailpit_http_port
      protocol    = "TCP"
    }
  }
}

# Optional envFrom in argocd/apps/pocket-id/values.yaml. Absent in prod.
resource "kubernetes_config_map_v1" "pocket_id_smtp" {
  count = var.mailpit_enabled && local.pocket_id_namespace != null ? 1 : 0

  metadata {
    name      = "pocket-id-smtp"
    namespace = local.pocket_id_namespace
  }

  data = {
    UI_CONFIG_DISABLED = "true"
    # ADR-055 (v3): env always wins over the UI, and with UI_CONFIG_DISABLED
    # SMTP_ENABLED must be set by hand.
    SMTP_ENABLED = "true"
    SMTP_HOST    = local.mailpit_smtp_host
    SMTP_PORT    = tostring(local.mailpit_smtp_port)
    SMTP_FROM    = "noreply@mailpit.local"
    SMTP_TLS     = "none"
    # v3 replaces EMAIL_ONE_TIME_ACCESS_AS_UNAUTHENTICATED_ENABLED.
    EMAIL_LOGIN_CODES            = "enabled"
    EMAIL_LOGIN_CODES_FOR_ADMINS = "true"
    # Gone in v3; kept for the first v3 start (upstream guide), a follow-up
    # removes it after the sandbox upgrade.
    EMAIL_LOGIN_NOTIFICATION_ENABLED = "false"
  }
}

# Optional envFrom in argocd/apps/vaultwarden/values.yaml. Absent in prod.
resource "kubernetes_config_map_v1" "vaultwarden_smtp" {
  count = var.mailpit_enabled && local.vaultwarden_namespace != null ? 1 : 0

  metadata {
    name      = "vaultwarden-smtp"
    namespace = local.vaultwarden_namespace
  }

  data = {
    SMTP_HOST     = local.mailpit_smtp_host
    SMTP_PORT     = tostring(local.mailpit_smtp_port)
    SMTP_SECURITY = "off"
    SMTP_FROM     = "vaultwarden@mailpit.local"
  }
}

# Ingress-only allow when the shared default-deny is on (still off by default).
resource "kubernetes_network_policy_v1" "mailpit_allow_smtp" {
  count = var.mailpit_enabled && var.network_policies_enabled && local.pocket_id_namespace != null ? 1 : 0

  metadata {
    name      = "mailpit-allow-smtp"
    namespace = local.mailpit_namespace
  }

  spec {
    pod_selector {
      match_labels = {
        app = local.mailpit_name
      }
    }

    policy_types = ["Ingress"]

    ingress {
      from {
        namespace_selector {
          match_labels = {
            "kubernetes.io/metadata.name" = local.pocket_id_namespace
          }
        }
      }

      dynamic "from" {
        for_each = local.vaultwarden_namespace != null ? [local.vaultwarden_namespace] : []

        content {
          namespace_selector {
            match_labels = {
              "kubernetes.io/metadata.name" = from.value
            }
          }
        }
      }

      ports {
        protocol = "TCP"
        port     = local.mailpit_smtp_port
      }
    }
  }
}
