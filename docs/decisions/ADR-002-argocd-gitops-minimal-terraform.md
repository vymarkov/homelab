# ADR-002: Argo CD GitOps for apps with minimal Terraform bootstrap

## Status

Accepted — **amended by [ADR-003](ADR-003-two-command-platform-bootstrap.md)**
(platform operators, including sops-secrets-operator, stay in Terraform for the
two-command bootstrap UX; apps remain Argo CD).

## Date

2026-09-14

## Context

`k8s-homelab` today installs most platform and app workloads with **Terraform
`helm_release`** (Tailscale Operator, CloudNativePG, Argo CD,
Atuin, Linkding, …). A few manifests already live under `argocd/`
(postgresql backups, atuin Database CR, argocd-backup CronJob, guestbook demo).
CRD ordering on first apply is why platform operators stay in Terraform.

Desired end state:

- **All day-2 Kubernetes applications and CRs** are deployed and reconciled by
  **Argo CD** from this repo.
- **Terraform** owns only what is **minimally necessary** to bootstrap the
  cluster and cloud APIs that Argo CD cannot create (chicken-egg, OAuth, DNS
  tunnels, encrypted provider credentials).
- Apps can be **enabled/disabled in Git** without deleting their source paths
  (same idea as Terraform `*_enabled` flags).

Constraints:

- Private ingress is Tailscale Operator (`ingressClassName: tailscale`); one
  public app (Linkding) uses a Cloudflare Tunnel.
- Secrets today are SOPS/age on tfvars plus Terraform `random_password` →
  Kubernetes Secrets. There is no in-cluster SOPS/ESO yet.
- Live volumes (PVCs, CNPG) must not be destroyed during migration.
- Disabling an app in Git must not blindly wipe PersistentVolumes.

## Decision

> **Amended by [ADR-003](ADR-003-two-command-platform-bootstrap.md):** platform
> operators (Argo CD, Tailscale Operator, CNPG **operator**,
> sops-secrets-operator) stay in **Terraform** for a two-command bootstrap.
> Argo CD owns **apps** and app-owned CRs. Ignore Decision items below that
> move those platform Helm charts to Argo.

1. Adopt **GitOps-first**: Argo CD is the control plane for Kubernetes **apps**
   and app-owned CRs. ~~operators (after bootstrap)~~ → see ADR-003 (platform
   operators remain Terraform).
2. Keep **Terraform** for platform bootstrap and cloud APIs (expanded vs the
   original “minimal” list — see ADR-003):
   1. Cluster + kubeconfig (e.g. `hetzner-k3s`) — often a separate prerequisite
   2. SOPS decrypt / providers / encrypted tfvars
   3. `tailscale_oauth_client` (Tailscale API → operator credentials)
   4. **First** Argo CD Helm install (chicken-egg)
   5. **Root Application** — one-shot kubectl (or thin TF); syncs ApplicationSet only
   6. Cloudflare Tunnel + DNS (Cloudflare API). Since ADR-036: Terraform
      only bootstraps the token Secret, the Atuin WAF rule and the Argo values
      flag; the tunnel, `cloudflared` and DNS belong to the Argo-managed
      cloudflare-operator.
   7. Bootstrap Kubernetes Secrets **until** in-cluster SOPS replaces them
      (S3 backup creds, DB passwords, tunnel token)
   8. Platform Helm: Tailscale Operator,
      sops-secrets-operator + age key Secret (ADR-003). CNPG operator is Argo
      (`platform-cnpg-operator`; ADR-003 amendment 2026-09-18).
3. **Tailscale Operator Helm** stays in Terraform beside the OAuth client
   (ADR-003). OAuth client creation itself stays in Terraform.
4. Move to Argo CD (paths listed in `argocd/config/features.yaml`):
    - Apps: Atuin
   - CNPG **operator** Helm + **app** CRs (Cluster / Databases / roles /
     ScheduledBackup under `argocd/postgresql`)
   - ~~`argocd/argocd-backup` workloads~~ → Terraform (`argocd_backup_enabled`, ADR-003 amendment)
   - Future apps from `TODO.md` (Mattermost, Redis, Nginx Ingress, …)
   - ~~sops-secrets-operator~~ → Terraform (ADR-003)
5. Use **ApplicationSet + features file** for app-of-apps:
   - Bootstrap Application: `argocd/root-app.yaml` → path `argocd/bootstrap`
     (ApplicationSet CR only — so `features.yaml` is never applied as a manifest)
   - Toggles: `argocd/config/features.yaml` (`enabled: "true"|"false"`,
     `autoSync`, `sourcePath`, `namespace`, `wave`). Global unless a profile
     overlay `features.<profile>.yaml` sets `enabled` (ADR-026).
   - ApplicationSet: `argocd/bootstrap/applicationset.yaml` generates child
     Applications for `enabled: "true"` only; conditional automated sync via
     `templatePatch` (not inline go-template inside `template.spec`)
   - `syncPolicy.preserveResourcesOnDeletion: true` so `enabled: "false"`
     removes the Application CR **without** cascading delete of cluster
     resources (safe default for volumes)
   - Workload paths under `argocd/`; `argocd/platform/` is **reference only**
     for TF-owned charts (do not enable while TF owns the release)
6. ~~Prefer sync waves when Argo installs platform pieces~~ — **superseded by
   ADR-003** (platform Helm is Terraform). Sync waves still apply to **app**
   ordering in ApplicationSet (e.g. Databases before apps, backups last).
7. Migration rule: **never `terraform destroy`** a Helm release Argo should
   keep — disable the TF flag and `terraform state rm` (or abandon) after Argo
   shows Synced/Healthy. Snapshot CNPG backups before stateful moves.
8. **Full uninstall** (remove a stateful app from the cluster) is a separate
   explicit operation from GitOps disable — migrate PVCs / change StorageClass,
   then Helm uninstall or TF disable with care.

```mermaid
flowchart TB
  subgraph tf [Terraform minimal]
    cluster[hetzner-k3s]
    oauth[tailscale_oauth_client]
    ts[Tailscale Operator optional]
    argo[Argo CD Helm]
    root[root Application]
    cf[Cloudflare tunnel and DNS]
    secrets[bootstrap Secrets]
  end
  subgraph gitops [Argo CD]
    appset[ApplicationSet]
    features[features.yaml toggles]
    platform[platform waves]
    workloads[apps wave 10+]
  end
  cluster --> oauth --> ts --> argo --> root --> appset
  features --> appset
  appset --> platform --> workloads
  cf --> workloads
  secrets --> platform
  secrets --> workloads
```

## Alternatives Considered

### Keep all Helm releases in Terraform forever

- Pros: One tool; apply-time validation (e.g. S3 probe); familiar today
- Cons: Dual mental model already started (`argocd/` + TF); CRD races; slower
  GitOps feedback; TODO/FIXME drift
- Rejected: Conflicts with the goal that all apps deploy via Argo CD

### Bootstrap Argo with a one-shot `helm install` / raw manifests only (no TF for Argo)

- Pros: Even smaller Terraform surface
- Cons: Loses repeatable DR path that already applies Terraform against a fresh
  Hetzner k3s; secrets/admin password wiring is ad hoc
- Rejected for now: Keep first Argo install in Terraform for DR/CI consistency;
  may revisit after app-of-apps is proven

### Directory of static Application manifests only (no ApplicationSet)

- Pros: Easy to read one YAML per app; no generator abstraction
- Cons: Enable/disable means deleting or moving files; duplicates Terraform
  `*_enabled` poorly; easy to accidentally sync `features`-like non-resources
- Rejected for toggles: keep source paths; drive membership with ApplicationSet
  + `features.yaml`

### Delete Application files / prune on disable without preserveResourcesOnDeletion

- Pros: Cluster matches Git aggressively
- Cons: Disabling a storage app would cascade into volume destruction risk
- Rejected: `preserveResourcesOnDeletion: true` on the ApplicationSet; full
  uninstall stays an explicit step

### Umbrella Helm chart with per-app `enabled: false`

- Pros: Familiar Helm conditions
- Cons: Different layout from per-app paths; a storage chart is a poor full no-op
- Rejected for now: ApplicationSet toggles fit the existing path layout better

### Put Application CRs next to each workload (current guestbook / backup style)

- Pros: Locality
- Cons: Easy to sync an Application that includes itself; no single root; TF
  used to create one-off Applications (`argocd_backup_application`) — removed
  per ADR-003
- Rejected as the long-term pattern: ApplicationSet owns children; workload
  dirs hold only deployable resources

### Move Cloudflare Tunnel and Tailscale OAuth into Argo

- Pros: More "everything in Git"
- Cons: Those are **cloud APIs**, not Kubernetes objects; would need custom
  controllers or `local-exec`-style hacks
- Rejected: Stay in Terraform (or equivalent cloud IaC)

## Consequences

### Positive

- Clear split: cloud/bootstrap in Terraform, cluster desired state in Git via Argo
- Same enable/disable UX as Terraform flags, without deleting app source trees
- Disabling storage apps does not cascade-delete PVCs by default
- Fixes known pain (CRD race on first apply) by design, not one-off FIXMEs
- DR story stays: Terraform brings up Argo + root app; ApplicationSet converges
  enabled apps

### Negative / risks

- Temporary **dual source of truth** while apps move from TF Helm to Argo
- Without ESO/SOPS-in-cluster, Secrets still depend on Terraform seeding
- Mis-ordered sync waves can break CNPG on an empty cluster
- Operators may think `enabled: "false"` fully uninstalls volumes — it does not
- ApplicationSet adds a small abstraction layer to learn

### Mitigations

- Phase migration: mirror values → root app → CRs/FIXMEs → stateless apps →
  media → CNPG split; disable TF flags only after Healthy
- Stubs under `argocd/apps/stubs/` so unmigrated apps can stay `enabled: "false"`
  until ready
- Document uninstall separately from GitOps disable in `argocd/apps/README.md`
- ADR + features.yaml as the checklist for what may leave Terraform

## Implementation notes

Scaffold (this change):

```text
argocd/
  root-app.yaml                 # → path argocd/bootstrap
  bootstrap/
    applicationset.yaml         # generates Applications from features
    kustomization.yaml          # kustomize base (ADR-026)
  profiles/<profile>/           # sibling overlay; resources: ../../bootstrap
  config/
    features.yaml               # enabled/autoSync/sourcePath/namespace/wave
    features.<profile>.yaml     # overlay: name + enabled only (ADR-026)
  apps/
    README.md
    stubs/                      # placeholders for not-yet-migrated apps
  platform/
    cnpg-operator/
  postgresql/ atuin/                # existing workload paths (kept)
  # argocd-backup/ removed — TF owns CronJob/Secret/RBAC
```

Example disable an app in Git (does not uninstall volumes):

```yaml
- name: app-example
  enabled: "false"
  ...
```

Local validation of Argo wiring and Terraform iteration uses **k3d**
(`just k3d-up`, [docs/k3d-dev-cluster.md](../k3d-dev-cluster.md)) with
`examples/complete/`.

Follow-ups:

- Terraform: create/apply `argocd/root-app.yaml` after Argo is up; stop creating
  one-off Applications in TF
- Gradually replace stubs with real Helm/Kustomize sources and disable matching
  `*_enabled` Terraform resources via `state rm`, not destroy
- Adopt ESO or KSOPS so bootstrap Secrets can shrink further
