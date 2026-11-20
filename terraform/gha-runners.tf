# ARC namespaces + GitHub PAT Secret + ingress-deny (ADR-027).
# Workloads are Argo: platform-gha-runner-scale-set-controller (arc-systems)
# and self-hosted-github-runners (arc-runners). Terraform does not helm_release
# those charts. DR/prod leave github_actions_runners_enabled false.
#
# Argo values fix runnerScaleSetName: gha-runners (shared GitHub name).
# Terraform owns namespaces, PAT Secret, and NetworkPolicies only — no
# apply-time name patch. Enable runners on one cluster at a time.
# Destroying this cluster's AutoscalingRunnerSet unregisters gha-runners
# only while no other cluster is registered under the same name.

locals {
  arc_systems_namespace = "arc-systems"
  arc_runners_namespace = "arc-runners"

  gha_runners_overlay_path = (
    fileexists("${path.module}/../argocd/config/features.${var.argocd_features_profile}.yaml")
    ? "${path.module}/../argocd/config/features.${var.argocd_features_profile}.yaml"
    : "${path.module}/../argocd/config/${var.argocd_features_profile}.yaml"
  )
  gha_runners_overlay_apps = try(concat(yamldecode(file(local.gha_runners_overlay_path)), []), [])
  gha_runners_overlay_names = [
    for item in local.gha_runners_overlay_apps : item.name
    if try(tostring(item.enabled), "") == "true"
  ]
  gha_controller_overlay_enabled = contains(local.gha_runners_overlay_names, "platform-gha-runner-scale-set-controller")
  gha_scaleset_overlay_enabled   = contains(local.gha_runners_overlay_names, "self-hosted-github-runners")
}

variable "github_actions_runners_enabled" {
  description = "Create arc-systems / arc-runners, PAT Secret gha-runner-github, and ingress-deny NetworkPolicies (workloads are Argo ARC apps)"
  type        = bool
  default     = false
}

variable "gha_runner_github_token" {
  description = "Fine-grained GitHub PAT (repository Administration: Read and write on vymarkov/k8s-homelab) for ARC scale-set registration. k3d: YAML gha_runners.github_token in the committed examples/complete/secrets.enc.yaml (mapped in examples/complete/main.tf). Prod: gha_runner_github_token in that cluster's tfvars (private homelab-infra repo). Never Helm values."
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
    error_message = "github_actions_runners_enabled (${var.github_actions_runners_enabled}) disagrees with Argo overlay for profile ${var.argocd_features_profile} enabling platform-gha-runner-scale-set-controller (${local.gha_controller_overlay_enabled}) and/or self-hosted-github-runners (${local.gha_scaleset_overlay_enabled}). Workload is git; namespaces/Secret are Terraform."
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

# ADR-005 exception: PAT is cluster-bootstrap material (Vitaly chose TF Secret,
# not a git SopsSecret CR). k3d: committed examples/complete/secrets.enc.yaml
# key gha_runners.github_token mapped to this variable. Prod:
# the deployment tfvars gha_runner_github_token. Key name github_token is chart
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
      error_message = "github_actions_runners_enabled is true but gha_runner_github_token is empty. k3d: set gha_runners.github_token in the committed examples/complete/secrets.enc.yaml (maps to this variable). Prod: set gha_runner_github_token in that cluster's tfvars (private homelab-infra repo). Workaround: TF_VAR_github_actions_runners_enabled=false (Argo overlay apps stay Degraded without namespaces)."
    }
  }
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
