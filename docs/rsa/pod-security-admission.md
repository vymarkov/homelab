# Pod Security Admission (PSA)

Kubernetes **Pod Security Admission** enforces security policies on pods by
**namespace labels**. It replaced the old PodSecurityPolicy API.

This lab hits PSA when a workload needs capabilities that the namespace level
forbids — most often **privileged** containers (Docker-in-Docker sidecars,
Tailscale hairpin proxies).

## Levels

| Level | Meaning |
| --- | --- |
| **restricted** | Hardened defaults (non-root, drop caps, no privilege escalation, …) |
| **baseline** | Common “safe” pods; **blocks** `privileged: true`, host namespaces, etc. |
| **privileged** | No extra Pod Security restrictions (still subject to RBAC, NetworkPolicy, …) |

Modes (which labels to set):

| Label key | Effect |
| --- | --- |
| `pod-security.kubernetes.io/enforce` | Reject violating pods |
| `pod-security.kubernetes.io/audit` | Log violations |
| `pod-security.kubernetes.io/warn` | Warn on create/update |

Example:

```yaml
metadata:
  labels:
    pod-security.kubernetes.io/enforce: privileged
    pod-security.kubernetes.io/audit: privileged
    pod-security.kubernetes.io/warn: privileged
```

Cluster defaults (many distributions) apply **baseline** when labels are unset
or when a profile is configured at the admission plugin. Always check the
namespace labels before assuming privileged pods can schedule.

## Lab namespaces that need `privileged`

| Namespace | Why | Owned by |
| --- | --- | --- |
| `coder-workspaces` | Coder ADR-009 template: privileged `docker:dind` sidecar | `terraform/coder-workspaces.tf` |
| `tailscale-system` | Hairpin Ingress proxies need privileged/sysctler | `terraform/tailscale.tf` (`kubernetes_labels.tailscale_system_psa`) |

See [ADR-008](../decisions/ADR-008-coder-templates-k8s.md) Decision §7 and
[coder-platform.md](../coder-platform.md) (Privileged workspaces).

## Symptom → check

If a Deployment shows `FailedCreate` / `ReplicaFailure` and events like:

```text
pods "…" is forbidden: violates PodSecurity "baseline:latest": privileged
  (container "…" must not set securityContext.privileged=true)
```

then the **namespace** is enforcing **baseline** (or stricter). Fix: set the
namespace labels to **privileged** (or change the workload so it does not need
privileged — e.g. Sysbox, later).

Related: a PVC on `local-path` with `WaitForFirstConsumer` stays **Pending**
until a pod can schedule — PSA blocks look like “agent never connects” in Coder
even though the UI says the workspace is Running.

## Quick commands

```bash
kubectl get ns coder-workspaces -o yaml | grep pod-security
kubectl label ns coder-workspaces \
  pod-security.kubernetes.io/enforce=privileged \
  pod-security.kubernetes.io/audit=privileged \
  pod-security.kubernetes.io/warn=privileged \
  --overwrite
```

Prefer applying via Terraform so labels survive namespace recreation.
