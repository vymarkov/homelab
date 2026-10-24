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
variable "linkding_enabled" {
  description = "Enable Linkding deployment"
  type        = bool
  default     = false
}
```

### Bad Practice

Hardcoding `count = 0` or `count = 1` directly in the resource:

```hcl
resource "helm_release" "linkding" {
  count = 0  # Disabled - bad practice!

  name       = "linkding"
  repository = "https://charts.pascaliske.dev"
  chart      = "linkding"
  # ...
}
```

### Good Practice

Use a variable with the ternary operator:

```hcl
resource "helm_release" "linkding" {
  count = var.linkding_enabled ? 1 : 0

  name       = "linkding"
  repository = "https://charts.pascaliske.dev"
  chart      = "linkding"
  # ...
}
```

### Related resources must follow the same pattern

When a Helm release has dependent resources (ingresses, secrets, PVCs), they must use the same enable variable:

```hcl
resource "helm_release" "linkding" {
  count = var.linkding_enabled ? 1 : 0

  name       = "linkding"
  repository = "https://charts.pascaliske.dev"
  chart      = "linkding"
  namespace  = "linkding"
  # ...
}

resource "kubernetes_ingress_v1" "linkding" {
  count = var.linkding_enabled ? 1 : 0

  metadata {
    name      = "linkding"
    namespace = "linkding"
  }
  # ...

  depends_on = [helm_release.linkding]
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

- Core infrastructure components (storage, operators): `default = false`
- Application workloads: Choose based on the component's importance
- Experimental or optional features: `default = false`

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
  linkding_namespace     = "linkding"
  postgresql_namespace   = "database"
}
```

### Shared namespaces

When multiple components share a namespace, define it once with a descriptive name:

```hcl
locals {
  media_namespace    = "media"
  database_namespace = "database"
}

resource "helm_release" "linkding" {
  namespace = local.media_namespace
  # ...
}
```
