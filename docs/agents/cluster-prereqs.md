# Agent notes: cluster prerequisites

Moved verbatim from `AGENTS.md` (loaded lazily; `AGENTS.md` links here).

## Cluster prerequisites for Kubernetes resources

Some Kubernetes APIs create objects that **look** ready after `terraform apply`
but do nothing useful until a **cluster-side dependency** is present. Distros
differ: do not assume the homelab k3s layout matches Talos, k3d, or CI.

### Planning rule (every change that adds or enables a K8s resource)

1. For **each** new or newly enabled Kubernetes resource / feature in the plan
   (not only rows already in the table below), ask: does this need a
   **cluster-side** controller, APIService, CRD, CSI, webhook, or addon that
   Terraform/Helm will **not** install as part of this change?
2. If yes, **verify on the live target kubecontext** you intend to apply to
   (hint columns below are not a guarantee). Prove with a concrete check
   (`kubectl get …`, `kubectl top`, APIService status, etc.).
3. If the dependency is **missing**: do not silently rely on “usually ships
   with this distro.” Keep the feature off / use a non-dependent shape on that
   cluster, **or** plan an **owned** install path in this repo (platform TF /
   Argo — details per component in an ADR/implement PR). Do not dual-install
   on top of a working bundled component without an explicit coexistence plan.
4. When you discover a recurring dep, **add a row** to the table and document
   it in the ADR / module README.

### Known cases (expand when new ones appear)

| Resource / feature | Needs ahead of time | Homelab k3s / k3d (hint) | Proxmox Talos (hint) | Notes |
| --- | --- | --- | --- | --- |
| **HPA** (CPU/memory) | **metrics-server** (or another `metrics.k8s.io` provider); container **CPU/memory requests** on the target Pods | Often bundled with k3s (homelab and k3d) — still confirm with `kubectl top nodes` / `kubectl get apiservice v1beta1.metrics.k8s.io` | Varies by cluster | HPA controller is built-in; without metrics it stays inactive / `FailedGetResourceMetric`. Fixed `replicas` (no HPA) does **not** need metrics-server. Owning metrics-server via TF (manual enable, default off, no live detect) is a **follow-up** implement/ADR — not defined here. |
| **Inline `nfs:` volume** (Jellyfin media, ADR-056; Plex media, ADR-057) | **NFS client** on every node that can run the pod (`nfs-common` on Ubuntu/Debian, `nfs-utils` on RHEL family) and TCP 2049 open to the server | k3s: install the package on each node. k3d: not needed, the profile uses a generated stand-in | Verify on the node: the kubelet must be able to mount NFSv4 | Kubelet mounts it; no CSI driver. Missing client: pod stays `ContainerCreating` with `mount.nfs` errors. Prove with a manual read-only mount from the node (ADR-056, NFS section). |
| **Host-network pod in namespace `plex`** (ADR-057) | PodSecurity admission: the namespace carries `pod-security.kubernetes.io/*: privileged` (Terraform, `plex_enabled`) | k3d / k3s: nothing enforced by default | `baseline` is enforced: without the labels the **Pod** is refused (a Deployment dry-run only warns) | Prove with a server-side dry-run of a Pod from the rendered pod template ([rollout](../rollouts/ADR-057-plex-media-server.md)). |
| **Plex host ports** (ADR-057) | `32400/tcp` and `32410`, `32412`, `32413`, `32414/udp` free on every node that can run the pod; no NodePort in `32400`–`32469` | Check `kubectl get svc -A` | Same | The range is inside the default NodePort range: a later NodePort on one of these numbers captures PMS traffic on every node. Checked on prod 2026-12-25: none in use. |

Agent rules:

- Creating an HPA (or similar) in Terraform does **not** install its metrics
  provider. “Object exists in plan” ≠ “feature works.”
- Always verify on the **same kubecontext** you will apply to before claiming
  autoscaling (or any metrics-/webhook-/CRD-backed behavior) is ready.

