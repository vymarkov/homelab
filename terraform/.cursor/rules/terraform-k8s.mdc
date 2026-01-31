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

## PVC Workload Scheduling

**Helm releases that require PVCs must be scheduled on nodes where Longhorn is running.**

When a Helm chart creates or uses Persistent Volume Claims (PVCs), the pods must be scheduled on nodes that have Longhorn storage available. This ensures the PVCs can be provisioned and mounted correctly.

### Why this matters

1. **Storage availability**: Longhorn replicas are only available on nodes running the Longhorn engine. Pods scheduled elsewhere cannot access their volumes.
2. **Data locality**: Scheduling workloads on Longhorn nodes improves I/O performance by keeping data close to the compute.
3. **Failure prevention**: Pods will enter `Pending` state indefinitely if scheduled on nodes without access to the storage backend.

### Implementation

Use node selectors or affinity rules to ensure PVC-dependent workloads run on Longhorn nodes:

```hcl
resource "helm_release" "my_stateful_app" {
  name             = "my-stateful-app"
  namespace        = "my-stateful-app"
  create_namespace = true
  repository       = "https://charts.example.com"
  chart            = "my-stateful-app"

  # Schedule on Longhorn nodes
  set {
    name  = "nodeSelector.node\\.longhorn\\.io/create-default-disk"
    value = "true"
  }
}
```

### Alternative: Using Affinity

For more complex scheduling requirements, use pod affinity:

```hcl
values = [yamlencode({
  affinity = {
    nodeAffinity = {
      requiredDuringSchedulingIgnoredDuringExecution = {
        nodeSelectorTerms = [{
          matchExpressions = [{
            key      = "node.longhorn.io/create-default-disk"
            operator = "In"
            values   = ["true"]
          }]
        }]
      }
    }
  }
})]
```

### How to identify Longhorn nodes

Longhorn nodes are typically labeled with:
- `node.longhorn.io/create-default-disk=true`

Verify available nodes with:
```bash
kubectl get nodes -l node.longhorn.io/create-default-disk=true
```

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
variable "longhorn_enabled" {
  description = "Enable Longhorn distributed storage deployment"
  type        = bool
  default     = false
}

variable "transmission_enabled" {
  description = "Enable Transmission torrent client deployment"
  type        = bool
  default     = false
}
```

### Bad Practice

Hardcoding `count = 0` or `count = 1` directly in the resource:

```hcl
resource "helm_release" "transmission" {
  count = 0  # Disabled - bad practice!

  name       = "transmission"
  repository = "https://bjw-s-labs.github.io/helm-charts"
  chart      = "app-template"
  # ...
}
```

### Good Practice

Use a variable with the ternary operator:

```hcl
resource "helm_release" "transmission" {
  count = var.transmission_enabled ? 1 : 0

  name       = "transmission"
  repository = "https://bjw-s-labs.github.io/helm-charts"
  chart      = "app-template"
  # ...
}
```

### Related resources must follow the same pattern

When a Helm release has dependent resources (ingresses, secrets, PVCs), they must use the same enable variable:

```hcl
resource "helm_release" "transmission" {
  count = var.transmission_enabled ? 1 : 0

  name       = "transmission"
  repository = "https://bjw-s-labs.github.io/helm-charts"
  chart      = "app-template"
  namespace  = "media"
  # ...
}

resource "kubernetes_ingress_v1" "transmission_tailscale" {
  count = var.transmission_enabled ? 1 : 0

  metadata {
    name      = "transmission"
    namespace = "media"
  }
  # ...

  depends_on = [helm_release.transmission]
}

resource "kubernetes_persistent_volume_claim_v1" "transmission_config" {
  count = var.transmission_enabled ? 1 : 0

  metadata {
    name      = "transmission-config"
    namespace = "media"
  }
  # ...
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
  transmission_namespace = "media"
  plex_namespace         = "media"
  postgresql_namespace   = "database"
  longhorn_namespace     = "longhorn-system"
}
```

### Shared namespaces

When multiple components share a namespace, define it once with a descriptive name:

```hcl
locals {
  media_namespace    = "media"
  database_namespace = "database"
}

resource "helm_release" "transmission" {
  namespace = local.media_namespace
  # ...
}

resource "helm_release" "plex" {
  namespace = local.media_namespace
  # ...
}
```
