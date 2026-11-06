# ARC namespaces + GitHub PAT Secret + ingress-deny (ADR-027).
# Workloads are Argo: platform-gha-runner-scale-set-controller (arc-systems)
# and self-hosted-github-runners (arc-runners). Terraform does not helm_release
# those charts. DR/prod leave github_actions_runners_enabled false.
#
# GitHub scale-set name / runs-on is gha-runners on prod, else
# gha-runners-<env> (from var.env only; not local.ts_suffix / MagicDNS).
# Destroying this cluster's AutoscalingRunnerSet unregisters that name only —
# not another cluster's scale set.

locals {
  arc_systems_namespace = "arc-systems"
  arc_runners_namespace = "arc-runners"
  # Prod: gha-runners. Else gha-runners-<env>. Derived from var.env only
  # (not local.ts_suffix / MagicDNS).
  gha_runner_scale_set_name = var.env == "prod" ? "gha-runners" : "gha-runners-${var.env}"

  gha_runners_overlay_path = "${path.module}/../argocd/config/features.${var.argocd_features_profile}.yaml"
  gha_runners_overlay_apps = fileexists(local.gha_runners_overlay_path) ? coalesce(try(yamldecode(file(local.gha_runners_overlay_path)), []), []) : []
  gha_runners_overlay_names = [
    for item in local.gha_runners_overlay_apps : item.name
    if try(tostring(item.enabled), "") == "true"
  ]
  gha_controller_overlay_enabled = contains(local.gha_runners_overlay_names, "platform-gha-runner-scale-set-controller")
  gha_scaleset_overlay_enabled   = contains(local.gha_runners_overlay_names, "self-hosted-github-runners")
  # Stage 1 of just provision sets argocd_root_app_enabled=false (no
  # ApplicationSet). The name patch must not run then.
  gha_runner_scale_set_patch_enabled = (
    var.github_actions_runners_enabled &&
    var.argocd_enabled &&
    var.argocd_root_app_enabled
  )
}

variable "github_actions_runners_enabled" {
  description = "Create arc-systems / arc-runners, PAT Secret gha-runner-github, and ingress-deny NetworkPolicies (workloads are Argo ARC apps)"
  type        = bool
  default     = false
}

variable "gha_runner_github_token" {
  description = "Fine-grained GitHub PAT (repository Administration: Read and write on vymarkov/k8s-homelab) for ARC scale-set registration. k3d: YAML gha_runners.github_token in the committed examples/complete/secrets.enc.yaml (mapped in examples/complete/main.tf). Prod: gha_runner_github_token in that cluster's terraform.enc.tfvars. Never Helm values."
  type        = string
  sensitive   = true
  default     = ""
}

# Overlay-vs-flag mismatch: warn only (same idea as verdaccio_profile). A failed
# check is a warning, not a plan error, and creates no resources (zero diff).
check "gha_runners_profile" {
  assert {
    condition = (
      var.github_actions_runners_enabled == local.gha_controller_overlay_enabled &&
      var.github_actions_runners_enabled == local.gha_scaleset_overlay_enabled
    )
    error_message = "github_actions_runners_enabled (${var.github_actions_runners_enabled}) disagrees with overlay features.${var.argocd_features_profile}.yaml enabling platform-gha-runner-scale-set-controller (${local.gha_controller_overlay_enabled}) and/or self-hosted-github-runners (${local.gha_scaleset_overlay_enabled}). Workload is git; namespaces/Secret are Terraform."
  }
}

resource "kubernetes_namespace_v1" "arc_systems" {
  count = var.github_actions_runners_enabled ? 1 : 0

  metadata {
    name = local.arc_systems_namespace
  }
}

# CRs with finalizers live here. depends_on arc_systems so Terraform destroys
# arc-runners first while the controller namespace (and, after Argo uninstall,
# any leftover controller) can still exist. Invert this edge and destroy hangs
# on AutoscalingRunnerSet / EphemeralRunner (ADR-019 / ADR-027 teardown).
resource "kubernetes_namespace_v1" "arc_runners" {
  count = var.github_actions_runners_enabled ? 1 : 0

  metadata {
    name = local.arc_runners_namespace
    labels = {
      "pod-security.kubernetes.io/enforce" = "privileged"
      "pod-security.kubernetes.io/audit"   = "privileged"
      "pod-security.kubernetes.io/warn"    = "privileged"
    }
  }

  depends_on = [kubernetes_namespace_v1.arc_systems]
}

# Live GitHub / Helm runnerScaleSetName for this cluster (not a secret).
resource "kubernetes_config_map_v1" "gha_runner_scale_set" {
  count = var.github_actions_runners_enabled ? 1 : 0

  metadata {
    name      = "gha-runner-scale-set"
    namespace = kubernetes_namespace_v1.arc_runners[0].metadata[0].name
  }

  data = {
    runnerScaleSetName = local.gha_runner_scale_set_name
  }

  lifecycle {
    precondition {
      condition = (
        can(regex("^[a-z0-9]([-a-z0-9]*[a-z0-9])?$", local.gha_runner_scale_set_name)) &&
        length(local.gha_runner_scale_set_name) <= 63 &&
        length("${local.gha_runner_scale_set_name}-gha-rs-no-permission") <= 63
      )
      error_message = "gha_runner_scale_set_name must be DNS-1123 and leave room for Helm suffix -gha-rs-no-permission (≤63). Shorten var.env."
    }
  }
}

# ADR-005 exception: PAT is cluster-bootstrap material (Vitaly chose TF Secret,
# not a git SopsSecret CR). k3d: committed examples/complete/secrets.enc.yaml
# key gha_runners.github_token mapped to this variable. Prod:
# terraform.enc.tfvars gha_runner_github_token. Key name github_token is chart
# variation C. Reloader is not watching arc-runners; rotate by updating the
# Secret then bouncing the listener / scale set.
resource "kubernetes_secret_v1" "gha_runner_github" {
  count = var.github_actions_runners_enabled ? 1 : 0

  metadata {
    name      = "gha-runner-github"
    namespace = kubernetes_namespace_v1.arc_runners[0].metadata[0].name
  }

  data = {
    github_token = var.gha_runner_github_token
  }

  lifecycle {
    precondition {
      condition     = length(var.gha_runner_github_token) > 0
      error_message = "github_actions_runners_enabled is true but gha_runner_github_token is empty. k3d: set gha_runners.github_token in the committed examples/complete/secrets.enc.yaml (maps to this variable). Prod: set gha_runner_github_token in that cluster's terraform.enc.tfvars. Workaround: TF_VAR_github_actions_runners_enabled=false (Argo overlay apps stay Degraded without namespaces)."
    }
  }
}

# Git default runnerScaleSetName is gha-runners-UNSET (invalid DNS-1123).
# This resource patches helm.parameters to local.gha_runner_scale_set_name
# (gha-runners / gha-runners-<env>) and verifies the live value. Fail-closed:
# no skip if kubectl/app/kubeconfig is missing. count is 0 while
# argocd_root_app_enabled is false so stage 1 of just provision does not wait
# 180s. Does not depends_on kubernetes_manifest.argocd_root — a targeted
# apply of this resource would otherwise apply root and can retarget
# spec.source.path. After Application recreate / chart bump that resets
# parameters, replace this resource (examples/complete:
# module.k8s.terraform_data.…[0]; a prod terraform/ root apply:
# terraform_data.gha_runner_scale_set_helm_name[0]):
#   terraform apply -replace='module.k8s.terraform_data.gha_runner_scale_set_helm_name[0]'
resource "terraform_data" "gha_runner_scale_set_helm_name" {
  count = local.gha_runner_scale_set_patch_enabled ? 1 : 0

  input = {
    name   = local.gha_runner_scale_set_name
    script = filesha256("${path.module}/../scripts/patch-gha-runner-scale-set-name.sh")
  }

  provisioner "local-exec" {
    interpreter = ["/usr/bin/env", "bash"]
    command     = "${path.module}/../scripts/patch-gha-runner-scale-set-name.sh"
    environment = {
      GHA_RUNNER_SCALE_SET_NAME = local.gha_runner_scale_set_name
    }
  }

  lifecycle {
    precondition {
      condition = (
        can(regex("^[a-z0-9]([-a-z0-9]*[a-z0-9])?$", local.gha_runner_scale_set_name)) &&
        length("${local.gha_runner_scale_set_name}-gha-rs-no-permission") <= 63
      )
      error_message = "gha_runner_scale_set_name must be DNS-1123 and leave room for Helm suffix -gha-rs-no-permission (≤63). Shorten var.env."
    }
  }

  depends_on = [
    kubernetes_secret_v1.gha_runner_github,
    kubernetes_config_map_v1.gha_runner_scale_set,
  ]
}

resource "kubernetes_network_policy_v1" "arc_systems_default_deny_ingress" {
  count = var.network_policies_enabled && var.github_actions_runners_enabled ? 1 : 0

  metadata {
    name      = "default-deny-ingress"
    namespace = kubernetes_namespace_v1.arc_systems[0].metadata[0].name
  }

  spec {
    pod_selector {}
    policy_types = ["Ingress"]
  }
}

resource "kubernetes_network_policy_v1" "arc_runners_default_deny_ingress" {
  count = var.network_policies_enabled && var.github_actions_runners_enabled ? 1 : 0

  metadata {
    name      = "default-deny-ingress"
    namespace = kubernetes_namespace_v1.arc_runners[0].metadata[0].name
  }

  spec {
    pod_selector {}
    policy_types = ["Ingress"]
  }
}

output "gha_runner_scale_set_name" {
  description = "GitHub Actions runs-on / ARC runnerScaleSetName for this cluster (gha-runners on prod, else gha-runners-<env>)"
  value       = var.github_actions_runners_enabled ? local.gha_runner_scale_set_name : null
}

output "gha_runner_scale_set_patch_enabled" {
  description = "Whether terraform_data.gha_runner_scale_set_helm_name is created (runners + Argo Helm + root Application)"
  value       = local.gha_runner_scale_set_patch_enabled
}
