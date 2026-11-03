# ARC namespaces + GitHub PAT Secret + ingress-deny (ADR-027).
# Workloads are Argo: platform-gha-runner-scale-set-controller (arc-systems)
# and self-hosted-github-runners (arc-runners). Terraform does not helm_release
# those charts. DR/prod leave github_actions_runners_enabled false.
#
# GitHub scale-set name / runs-on is gha-runners${local.ts_suffix} (same env
# suffix as Tailscale hosts). Destroying this cluster's AutoscalingRunnerSet
# unregisters that name only — not another cluster's scale set.

locals {
  arc_systems_namespace = "arc-systems"
  arc_runners_namespace = "arc-runners"
  # Prod (empty ts_suffix): gha-runners. Else gha-runners-<env>.
  gha_runner_scale_set_name = "gha-runners${local.ts_suffix}"

  gha_runners_overlay_path = "${path.module}/../argocd/config/features.${var.argocd_features_profile}.yaml"
  gha_runners_overlay_apps = fileexists(local.gha_runners_overlay_path) ? coalesce(try(yamldecode(file(local.gha_runners_overlay_path)), []), []) : []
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
  description = "Fine-grained GitHub PAT (repository Administration: Read and write on vymarkov/k8s-homelab) for ARC scale-set registration. SOPS tfvars / examples/complete secrets.enc.yaml. Never Helm values."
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
      error_message = "gha-runners$${ts_suffix} must be DNS-1123 and leave room for Helm suffix -gha-rs-no-permission (≤63). Shorten var.env."
    }
  }
}

# ADR-005 exception: PAT is cluster-bootstrap material from SOPS tfvars (Vitaly
# chose TF Secret, not a git SopsSecret). Per-cluster SOPS (not the committed
# examples/complete/secrets.enc.yaml). Key name github_token is chart variation
# C. Reloader is not watching arc-runners; rotate by updating the Secret then
# bouncing the listener / scale set.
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
      error_message = "github_actions_runners_enabled requires gha_runner_github_token (fine-grained PAT, SOPS; never Helm values)."
    }
  }
}

# AppSet git default is runnerScaleSetName=gha-runners (empty suffix). Non-prod
# must override helm.parameters so two k3d clusters do not share one GitHub
# registration. ignoreApplicationDifferences keeps AppSet from reverting this.
resource "terraform_data" "gha_runner_scale_set_helm_name" {
  count = var.github_actions_runners_enabled ? 1 : 0

  input = local.gha_runner_scale_set_name

  provisioner "local-exec" {
    interpreter = ["/usr/bin/env", "bash", "-c"]
    command     = <<-EOT
      set -euo pipefail
      if ! command -v kubectl >/dev/null 2>&1; then
        echo "kubectl not on PATH; skip runnerScaleSetName patch"
        exit 0
      fi
      for _ in $(seq 1 36); do
        if kubectl -n argocd get application self-hosted-github-runners >/dev/null 2>&1; then
          patch=$(kubectl -n argocd get application self-hosted-github-runners -o json | python3 -c '
import json, os, sys
app = json.load(sys.stdin)
name = json.loads(os.environ["GHA_RUNNER_SCALE_SET_NAME_JSON"])
sources = app.get("spec", {}).get("sources") or []
for src in sources:
    if src.get("chart") == "gha-runner-scale-set":
        helm = src.setdefault("helm", {})
        helm["parameters"] = [{"name": "runnerScaleSetName", "value": name}]
print(json.dumps({"spec": {"sources": sources}}))
')
          kubectl -n argocd patch application self-hosted-github-runners --type=merge -p "$patch"
          exit 0
        fi
        sleep 5
      done
      echo "Application self-hosted-github-runners not yet present; skip runnerScaleSetName patch"
    EOT
    environment = {
      GHA_RUNNER_SCALE_SET_NAME_JSON = jsonencode(local.gha_runner_scale_set_name)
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
  description = "GitHub Actions runs-on / ARC runnerScaleSetName for this cluster (gha-runners plus ts_suffix)"
  value       = var.github_actions_runners_enabled ? local.gha_runner_scale_set_name : null
}
