---
description: Best practices for Terraform with Kubernetes and Helm
globs: ["*.tf"]
---

# Terraform Kubernetes Best Practices

## Namespace Creation

**Do not create Kubernetes namespaces via Terraform when deploying Helm releases.**

When a Helm chart is being deployed, let the Helm release create its own namespace using `create_namespace = true` instead of creating a separate `kubernetes_namespace` resource.

### Why this matters

1. **Lifecycle coupling**: The namespace should be tied to the Helm release lifecycle. If the release is destroyed, the namespace should go with it.
2. **Dependency management**: Creating namespaces separately introduces unnecessary Terraform dependencies and ordering issues.
3. **Helm convention**: Helm's `--create-namespace` flag exists precisely for this purpose - it's the idiomatic approach.
4. **Cleaner state**: Fewer Terraform resources to manage means simpler state and fewer potential drift issues.

### Bad Practice

```hcl
resource "kubernetes_namespace" "my_app" {
  metadata {
    name = "my-app"
  }
}

resource "helm_release" "my_app" {
  name       = "my-app"
  namespace  = kubernetes_namespace.my_app.metadata[0].name
  repository = "https://charts.example.com"
  chart      = "my-app"
}
```

### Good Practice

```hcl
resource "helm_release" "my_app" {
  name             = "my-app"
  namespace        = "my-app"
  create_namespace = true
  repository       = "https://charts.example.com"
  chart            = "my-app"
}
```

### Exception

Creating a namespace separately is acceptable when:
- Multiple Helm releases share the same namespace
- The namespace requires special annotations/labels not managed by Helm
- The namespace must persist after Helm releases are removed
- You're deploying raw Kubernetes manifests without Helm

In this repo the namespace exceptions are: `sops`
(`terraform/sops-secrets-operator.tf`, `create_namespace = false` so the age key
Secret exists first), PostgreSQL (namespace created separately), `garage`
(`helm_release.garage` in `terraform/object-storage.tf`), namespaces Terraform
writes into before Argo syncs (`coder`, `homepage`, `pocket-id`), TF-owned
`arc-systems` / `arc-runners` (ADR-027, `github_actions_runners_enabled`;
`arc_runners` `depends_on` `arc_systems` so runners destroy first), the shared
`platform-apps` / `platform-system` (ADR-019, `terraform/namespaces.tf` only)
and `cloudflare-operator-system` (ADR-036, always created in
`terraform/cloudflare.tf`) — the Argo rows for the last two set `createNamespace: "false"`.
`atuin` is the one Git-owned exception (`argocd/bootstrap/namespaces.yaml`).

---

## Helm Release Enable/Disable Variables

**Every `helm_release` resource must be controllable via a Terraform variable.**

Helm releases should be enabled or disabled using a boolean variable with the `count` meta-argument. This allows operators to selectively deploy components without modifying Terraform code. 

### Why this matters

1. **Environment flexibility**: Different environments (dev, staging, prod) may need different components enabled.
2. **Incremental rollouts**: New components can be introduced as disabled by default and enabled when ready.
3. **Resource management**: Temporarily disable expensive or problematic components without removing code.
4. **Clean diffs**: Toggling a variable is cleaner than commenting out or modifying resource blocks.

### Variable naming convention

Use the pattern `<component>_enabled` for the variable name:

```hcl
variable "my_app_enabled" {
  description = "Enable my-app deployment"
  type        = bool
  default     = false
}
```

### Bad Practice

Hardcoding `count = 0` or `count = 1` directly in the resource:

```hcl
resource "helm_release" "my_app" {
  count = 0  # Disabled - bad practice!

  name       = "my-app"
  chart      = "my-app"
  # ...
}
```

### Good Practice

Use a variable with the ternary operator:

```hcl
resource "helm_release" "my_app" {
  count = var.my_app_enabled ? 1 : 0

  name       = "my-app"
  chart      = "my-app"
  # ...
}
```

### Related resources must follow the same pattern

When a Helm release has dependent resources (ingresses, secrets, PVCs), they must use the same enable variable:

```hcl
resource "helm_release" "my_app" {
  count = var.my_app_enabled ? 1 : 0

  name       = "my-app"
  chart      = "my-app"
  namespace  = "my-app"
  # ...
}

resource "kubernetes_ingress_v1" "my_app" {
  count = var.my_app_enabled ? 1 : 0

  metadata {
    name      = "my-app"
    namespace = "my-app"
  }
  # ...

  depends_on = [helm_release.my_app]
}
```

### Referencing resources with count

When referencing resources that use `count`, use index notation:

```hcl
# When the resource uses count
resource "helm_release" "app" {
  count = var.app_enabled ? 1 : 0
  # ...
}

# Reference it with [0] index
resource "kubernetes_ingress_v1" "app" {
  count = var.app_enabled ? 1 : 0

  # ...
  depends_on = [helm_release.app[0]]
}

# Or use splat for conditional dependencies
depends_on = [helm_release.app]
```

### Default values

Every `<component>_enabled` toggle defaults to `false` (prod safety). The
local k3d wrapper turns components on with a literal in
`examples/complete/main.tf`, never by flipping the module default.

Mark variables that carry credentials `sensitive = true`.

---

## Namespace Naming in Locals Block

**Namespace names must be declared in the `locals` block and referenced from there when needed.**

All Kubernetes namespace names should be defined as local values rather than hardcoded strings throughout the configuration. This ensures consistency and makes namespace management easier.

### Why this matters

1. **Single source of truth**: Defining the namespace once prevents typos and inconsistencies across resources.
2. **Easy refactoring**: Changing a namespace name requires updating only one location.
3. **Readability**: Local values make it clear what namespaces are being used in the module.
4. **Consistency**: All resources referencing the same namespace are guaranteed to use the same value.

### Bad Practice

Hardcoding namespace strings directly in resources:

```hcl
resource "helm_release" "my_app" {
  name             = "my-app"
  namespace        = "my-app"
  create_namespace = true
  # ...
}

resource "kubernetes_ingress_v1" "my_app" {
  metadata {
    name      = "my-app"
    namespace = "my-app"  # Hardcoded - bad practice!
  }
  # ...
}
```

### Good Practice

Declare namespace in locals and reference it:

```hcl
locals {
  my_app_namespace = "my-app"
}

resource "helm_release" "my_app" {
  name             = "my-app"
  namespace        = local.my_app_namespace
  create_namespace = true
  # ...
}

resource "kubernetes_ingress_v1" "my_app" {
  metadata {
    name      = "my-app"
    namespace = local.my_app_namespace
  }
  # ...
}
```

### Naming convention

Use the pattern `<component>_namespace` for the local value name:

```hcl
locals {
  my_app_namespace     = "my-app"
  postgresql_namespace = "database"
}
```

### Shared namespaces (`platform-apps`, `platform-system`, ADR-019)

New apps go into `platform-apps` (apps people open) or `platform-system`
(things other apps depend on). Terraform owns both in `terraform/namespaces.tf`
with no `count`, no flag and no `prevent_destroy`. Reference them as
`kubernetes_namespace_v1.platform_apps.metadata[0].name` (or
`.platform_system`), never by literal or a `local.*_namespace`. A shared
namespace has no runtime Secret isolation: run the checklist in
[docs/agents/shared-namespaces.md](../agents/shared-namespaces.md) for every
change there. Operators whose CRs carry finalizers never go there; each gets
its own `<operator>-system` namespace.

For any other namespace shared by several releases, define it once in `locals`:

```hcl
locals {
  media_namespace    = "media"
  database_namespace = "database"
}

resource "helm_release" "my_app" {
  namespace = local.media_namespace
  # ...
}
```

---

## Local Helm charts (`helm/charts/`)

Any change under `helm/charts/**` must bump that chart's `Chart.yaml`
`version`: the provider does not diff rendered templates, so an unbumped
template edit can plan as No changes.

- Do **not** set `helm_release.version` in HCL. For a local chart
  hashicorp/helm 3.1.1 reads `version` from `Chart.yaml` (`ModifyPlan`); a
  mismatched pin fails plan (`Planned version is different from configured
  version`).
- Do **not** set `upgrade_install = true` (the plan then uses the installed
  version, not `Chart.yaml`).
- CI (`.github/workflows/helm-charts.yaml`) runs `helm lint`, `helm template`
  and a version check over every changed `helm/charts/*/` directory; a chart
  with no `Chart.yaml` on `master` passes (the PR that adds it).
