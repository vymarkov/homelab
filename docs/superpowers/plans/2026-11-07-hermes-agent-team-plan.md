# Hermes Agent team (ADR-029) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Deploy a single Hermes **leader** on `platform-apps` via `jyje/hermes-agent` 1.23.0 behind an ApplicationSet **list** roster (length 1), with Pocket ID OIDC dashboard, Tailscale API, Telegram, OpenRouter, Homepage, and k3d+prod overlays on — proven on local k3d.

**Architecture:** Terraform owns ConfigMap + public Pocket ID client + NetworkPolicy. Argo directory Application syncs the SopsSecret. A dedicated ApplicationSet (`hermes-roster`) list-generates one Helm release per roster entry (v1: leader only). Chart Ingress hosts are per-profile via `valueFiles`. Primary state is SQLite on a 20Gi PVC (Postgres = ADR-030, out of scope).

**Tech Stack:** Argo CD ApplicationSet, jyje `hermes-agent` 1.23.0, `nousresearch/hermes-agent:v0.23.0`, SOPS/age, Terraform kubernetes + pocketid, Tailscale Ingress, Pocket ID, OpenRouter, Telegram.

**Spec:** `docs/superpowers/specs/2026-11-07-hermes-agent-team-design.md`  
**ADRs:** `docs/decisions/ADR-029-hermes-agent.md`, `docs/decisions/ADR-030-hermes-postgres-state-follow-up.md`

## Global Constraints

- Chart: **`hermes-agent` `1.23.0`** from `https://jyje.github.io/hermes-agent-helm` (tgz digest `sha256:954d34500e30c50044ac6b812e89dc3a66dcba5169257e33f3fe80ffac09b8f4`)
- Image: `docker.io/nousresearch/hermes-agent:v0.23.0@sha256:adb7890916de63245523492be8f68f9d2095fecbec4e2a6dab7960381f0fc002`
- Namespace: **`platform-apps`**; objects `hermes` / `hermes-*` (leader release name `hermes-leader`)
- Secret name: **`hermes-leader`** (OpenRouter + Telegram + `API_SERVER_KEY`)
- ConfigMap name: **`hermes-config`** keys `OIDC_ISSUER`, `DASHBOARD_HOST`, `DASHBOARD_URL`, `API_HOST`, `API_URL`, `OIDC_CLIENT_ID`
- Pocket ID: group `hermes-users`, client_id **`hermes`**, **`is_public = true`**, PKCE, callback `https://<DASHBOARD_URL>/auth/callback` — **no** TF OIDC Secret
- Hosts: `hermes${ts_suffix}` and `hermes-api${ts_suffix}` where `ts_suffix = env=="prod" ? "" : "-${env}"`
- PVC: **20Gi** `local-path`; `team.enabled: false`; Webapp off; no DinD; no CNPG
- Homepage: annotations on **dashboard** Ingress only (group **Tools**) — ApplicationSet `homepage:` block is **app-template-only**; do not rely on it for this chart
- Never apply `terraform/` (Neon) against k3d; use `examples/complete/`
- Never commit `.env`, age private keys, or plaintext secret files
- Commit steps **optional** unless the user asked to commit
- **Required merge gate:** Task 6 live **k3d** verification. Do not mark complete / TODO done until Task 6 passes (or owner waives in writing).

## File map

| Path | Responsibility |
| --- | --- |
| `terraform/hermes-agent.tf` | Locals, ConfigMap `hermes-config` |
| `terraform/pocketid-oidc.tf` | Group `hermes-users` + public client `hermes` |
| `terraform/network-policies.tf` | Allow Tailscale → 9119 + 8642 |
| `terraform/variables.tf` | `hermes_agent_enabled` |
| `examples/complete/variables.tf` + `main.tf` + README | Wire flag default `true` for sandbox |
| `examples/disaster-recovery/main.tf` | Pass-through flag if DR tests should participate (default false OK) |
| `argocd/apps/hermes-agent/values.yaml` | Shared leader Helm values |
| `argocd/apps/hermes-agent/values-leader.yaml` | Leader-only knobs (`fullnameOverride`, team off) |
| `argocd/apps/hermes-agent/values-k3d.yaml` | k3d Ingress hosts + Homepage href + trustedProxies |
| `argocd/apps/hermes-agent/values-prod.yaml` | prod Ingress hosts + Homepage href + trustedProxies |
| `argocd/apps/hermes-agent/roster.yaml` | List elements for ApplicationSet (v1: leader) |
| `argocd/apps/hermes-agent/secrets/sopssecret-hermes-leader.enc.yaml` | Encrypted SopsSecret |
| `argocd/bootstrap/hermes-roster-applicationset.yaml` | Git-files roster → Helm Applications |
| `argocd/bootstrap/kustomization.yaml` | Include new ApplicationSet |
| `argocd/profiles/k3d/kustomization.yaml` | Patch roster AS valueFiles path / profile like features |
| `argocd/config/features.yaml` | `app-hermes-agent-secrets` (base off) |
| `argocd/config/features.k3d.yaml` / `features.prod.yaml` | Enable secrets |
| `docs/superpowers/specs/2026-11-07-hermes-agent-team-design.md` | Status → approved |
| `TODO.md` | Leave open until Task 6 passes |

---

### Task 1: Mark design approved + Terraform surface

**Files:**
- Modify: `docs/superpowers/specs/2026-11-07-hermes-agent-team-design.md` (status line)
- Create: `terraform/hermes-agent.tf`
- Modify: `terraform/variables.tf`
- Modify: `terraform/pocketid-oidc.tf`
- Modify: `terraform/network-policies.tf`
- Modify: `examples/complete/variables.tf`, `examples/complete/main.tf`, `examples/complete/README.md`
- Modify: `examples/disaster-recovery/main.tf` (pass `hermes_agent_enabled = var.hermes_agent_enabled` or hardcode `false` with comment — prefer variable default false in DR)

**Interfaces:**
- Consumes: `local.ts_suffix`, `local.pocket_id_app_url`, `var.tailnet_network_name`, `kubernetes_namespace_v1.platform_apps`
- Produces: ConfigMap `hermes-config`; Pocket ID group/client; NP `hermes-leader-allow-ingress`; variable `hermes_agent_enabled`

- [ ] **Step 1: Flip design status**

In the spec header, set:

```markdown
- **Status:** approved
```

Remove the “await user review before writing-plans” clause.

- [ ] **Step 2: Add variable**

In `terraform/variables.tf`:

```hcl
variable "hermes_agent_enabled" {
  description = "Enable Hermes TF objects (ConfigMap hermes-config, Pocket ID public client) in platform-apps; workload is Argo hermes-roster"
  type        = bool
  default     = false
}
```

- [ ] **Step 3: Create `terraform/hermes-agent.tf`**

```hcl
# Hermes Agent public URL surface (ADR-029). Terraform owns ConfigMap
# hermes-config; workload + chart Ingress stay Argo hermes-roster.
# Namespace: platform-apps (ADR-019). Public Pocket ID client — no OIDC Secret.

locals {
  hermes_dashboard_ts_host = "hermes${local.ts_suffix}"
  hermes_api_ts_host       = "hermes-api${local.ts_suffix}"
  hermes_dashboard_host    = "${local.hermes_dashboard_ts_host}.${var.tailnet_network_name}.ts.net"
  hermes_api_host          = "${local.hermes_api_ts_host}.${var.tailnet_network_name}.ts.net"
  hermes_dashboard_url     = "https://${local.hermes_dashboard_host}"
  hermes_api_url           = "https://${local.hermes_api_host}"
  hermes_dashboard_port    = 9119
  hermes_api_port          = 8642
  hermes_oidc_client_id    = "hermes"
}

resource "kubernetes_config_map_v1" "hermes_config" {
  count = var.hermes_agent_enabled ? 1 : 0

  metadata {
    name      = "hermes-config"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }

  data = {
    OIDC_ISSUER     = local.pocket_id_app_url
    OIDC_CLIENT_ID  = local.hermes_oidc_client_id
    DASHBOARD_HOST  = local.hermes_dashboard_host
    DASHBOARD_URL   = local.hermes_dashboard_url
    API_HOST        = local.hermes_api_host
    API_URL         = local.hermes_api_url
  }
}
```

- [ ] **Step 4: Pocket ID group + public client**

Append to `terraform/pocketid-oidc.tf` (same `count` pattern as other clients; gate with `var.pocketid_oidc_enabled && var.hermes_agent_enabled` for the client if you want TF objects only when Hermes is on — group may use `pocketid_oidc_enabled` alone; prefer **both flags** for client+group to avoid orphan IdP objects):

```hcl
resource "pocketid_group" "hermes_users" {
  count = var.pocketid_oidc_enabled && var.hermes_agent_enabled ? 1 : 0

  name          = "hermes-users"
  friendly_name = "Hermes users"
}

resource "pocketid_client" "hermes" {
  count = var.pocketid_oidc_enabled && var.hermes_agent_enabled ? 1 : 0

  name         = "Hermes"
  client_id    = "hermes"
  is_public    = true
  pkce_enabled = true

  callback_urls       = ["${local.hermes_dashboard_url}/auth/callback"]
  allowed_user_groups = [pocketid_group.hermes_users[0].id]
}
```

**Do not** create `kubernetes_secret_v1` for Hermes OIDC (public client).

- [ ] **Step 5: NetworkPolicy**

In `terraform/network-policies.tf`, add (mirror `onetimesecret_allow_ingress` shape; pod selector must match chart labels — verify with `helm template` in Task 2; expected instance label `app.kubernetes.io/instance: hermes-leader` if release name is `hermes-leader`):

```hcl
resource "kubernetes_network_policy_v1" "hermes_leader_allow_ingress" {
  count = var.network_policies_enabled && var.hermes_agent_enabled ? 1 : 0

  metadata {
    name      = "hermes-leader-allow-ingress"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }

  spec {
    pod_selector {
      match_labels = {
        "app.kubernetes.io/instance" = "hermes-leader"
      }
    }
    policy_types = ["Ingress"]
    ingress {
      from {
        namespace_selector {
          match_labels = {
            "kubernetes.io/metadata.name" = "tailscale-system"
          }
        }
      }
      ports {
        port     = local.hermes_dashboard_port
        protocol = "TCP"
      }
      ports {
        port     = local.hermes_api_port
        protocol = "TCP"
      }
    }
  }
}
```

Ensure `local.hermes_dashboard_port` / `hermes_api_port` are visible (defined in `hermes-agent.tf` locals — network-policies.tf can reference `local.*` from the same module).

- [ ] **Step 6: Wire examples/complete**

`examples/complete/variables.tf`:

```hcl
variable "hermes_agent_enabled" {
  description = "Enable Hermes ConfigMap + Pocket ID public client (ADR-029)"
  type        = bool
  default     = true
}
```

`examples/complete/main.tf`: pass `hermes_agent_enabled = var.hermes_agent_enabled` into the module. Document the row in `examples/complete/README.md`.

- [ ] **Step 7: Validate Terraform**

Run:

```bash
devbox run -- terraform -chdir=examples/complete init -backend=false
devbox run -- terraform -chdir=examples/complete validate
```

Expected: Validate successful (or only pre-existing unrelated errors). Fix Hermes HCL until clean.

- [ ] **Step 8: Optional commit**

```bash
git add terraform/hermes-agent.tf terraform/variables.tf terraform/pocketid-oidc.tf terraform/network-policies.tf examples/complete/ examples/disaster-recovery/main.tf docs/superpowers/specs/2026-11-07-hermes-agent-team-design.md
git commit -m "feat(hermes): Terraform ConfigMap, public Pocket ID client, NP"
```

---

### Task 2: Helm values (leader) + `helm template` smoke

**Files:**
- Create: `argocd/apps/hermes-agent/values.yaml`
- Create: `argocd/apps/hermes-agent/values-leader.yaml`
- Create: `argocd/apps/hermes-agent/values-k3d.yaml`
- Create: `argocd/apps/hermes-agent/values-prod.yaml`

**Interfaces:**
- Consumes: chart 1.23.0 value schema (`dashboard`, `apiServer`, `ingress`, `persistence`, `extraEnvFrom`, `image`, `config`)
- Produces: renderable manifests with Service ports 9119+8642, Ingress class `tailscale`, Secret ref `hermes-leader`, ConfigMap env for OIDC

- [ ] **Step 1: Pull chart once for reference**

```bash
tmpdir=$(mktemp -d)
curl -fsSL https://jyje.github.io/hermes-agent-helm/hermes-agent-1.23.0.tgz | tar -xz -C "$tmpdir"
# Read values.yaml keys: dashboard, apiServer, ingress, persistence, extraEnvFrom, image
```

- [ ] **Step 2: Write `values.yaml` (shared)**

Use this shape (adjust key paths to match chart 1.23.0 after Step 1 — do not invent keys the chart ignores):

```yaml
# Hermes leader — shared (ADR-029). Chart: jyje hermes-agent 1.23.0
# Secrets via extraEnvFrom only. Image override past chart appVersion v0.22.5.

fullnameOverride: hermes-leader
replicaCount: 1

image:
  repository: docker.io/nousresearch/hermes-agent
  tag: "v0.23.0@sha256:adb7890916de63245523492be8f68f9d2095fecbec4e2a6dab7960381f0fc002"

persistence:
  enabled: true
  size: 20Gi
  storageClassName: local-path

# Prefer chart values-hardened.yaml ideas once template-verified:
# podSecurityContext / securityContext / tmpfs for /run /tmp

config:
  model:
    provider: openrouter
    default: openrouter/auto   # replace with a concrete cheap model id you accept in implement
  terminal:
    backend: local
  dashboard:
    oauth:
      self_hosted:
        # Non-secret; must match Pocket ID client_id and ConfigMap OIDC_ISSUER at runtime.
        # Prefer env from ConfigMap if the chart supports HERMES_DASHBOARD_OIDC_* via extraEnv.
        issuer: ""    # filled via env/extraEnv from hermes-config — leave empty if env wins
        client_id: hermes

dashboard:
  enabled: true
  auth:
    provider: oidc
  # trustedProxies: set per-profile overlays after measuring Tailscale/pod CIDR

apiServer:
  enabled: true

service:
  enabled: true
  # Expose dashboard 9119 and API 8642 per chart service.port / extra ports docs

extraEnvFrom:
  - secretRef:
      name: hermes-leader
  - configMapRef:
      name: hermes-config

# Map ConfigMap keys to Hermes env if chart does not auto-map:
# extraEnv with valueFrom configMapKeyRef for HERMES_DASHBOARD_OIDC_ISSUER,
# HERMES_DASHBOARD_OIDC_CLIENT_ID, and public URL / HERMES_DASHBOARD=1 as required.

team:
  enabled: false

ingress:
  enabled: true
  className: tailscale
  # hosts/tls filled in values-k3d.yaml / values-prod.yaml
```

If the chart uses a single Ingress host, use **two Ingress resources** via chart-supported extra ingress / `httpRoute` / values pattern discovered in Step 1 — goal is two MagicDNS names. If the chart only supports one Ingress, put dashboard on Ingress and document API as ClusterIP+Tailscale Service ExternalName alternative — **prefer chart dual listener** from `values-ingress-listeners.yaml` upstream example.

- [ ] **Step 3: `values-leader.yaml`**

```yaml
fullnameOverride: hermes-leader
team:
  enabled: false
```

- [ ] **Step 4: Profile overlays**

`values-prod.yaml`:

```yaml
dashboard:
  publicUrl: https://hermes.tailc64409.ts.net   # replace tailnet if different; must match TF
  trustedProxies: []  # fill after k3d/prod measure
ingress:
  hosts:
    - host: hermes.tailc64409.ts.net
      paths: [{ path: /, pathType: Prefix }]
  # Second host/API: follow chart dual-ingress example
# Homepage annotations on dashboard Ingress:
# gethomepage.dev/enabled: "true"
# gethomepage.dev/name: Hermes
# gethomepage.dev/group: Tools
# gethomepage.dev/icon: mdi-robot
# gethomepage.dev/description: Hermes Agent leader
# gethomepage.dev/href: https://hermes.tailc64409.ts.net
# gethomepage.dev/pod-selector: app.kubernetes.io/instance=hermes-leader
```

`values-k3d.yaml`: same with `hermes-homelab-sandbox-101` / `hermes-api-homelab-sandbox-101` hosts (match `examples/complete` `env` / tailnet used elsewhere — copy exact suffix from `onetimesecret` k3d overlay).

- [ ] **Step 5: helm template**

```bash
devbox run -- helm template hermes-leader \
  oci://ghcr.io/jyje/hermes-agent-helm/hermes-agent --version 1.23.0 \
  -f argocd/apps/hermes-agent/values.yaml \
  -f argocd/apps/hermes-agent/values-leader.yaml \
  -f argocd/apps/hermes-agent/values-k3d.yaml \
  -n platform-apps > /tmp/hermes-leader.yaml
rg -n "kind: (Deployment|StatefulSet|Ingress|Service|PersistentVolumeClaim)" /tmp/hermes-leader.yaml
rg -n "9119|8642|hermes-leader|extraEnvFrom|hermes-config" /tmp/hermes-leader.yaml
```

Expected: one workload, PVC 20Gi, services/ingress for dashboard+API, envFrom references present. Fix values until true. Note actual label `app.kubernetes.io/instance` for the NP in Task 1 (amend TF if needed).

- [ ] **Step 6: Optional commit**

```bash
git add argocd/apps/hermes-agent/
git commit -m "feat(hermes): leader Helm values for jyje chart 1.23.0"
```

---

### Task 3: Encrypted SopsSecret + features secrets app

**Files:**
- Create: `argocd/apps/hermes-agent/secrets/sopssecret-hermes-leader.enc.yaml`
- Modify: `argocd/config/features.yaml`
- Modify: `argocd/config/features.k3d.yaml`
- Modify: `argocd/config/features.prod.yaml`

**Interfaces:**
- Consumes: age recipient from `.sops.yaml` / existing SopsSecrets
- Produces: Secret `hermes-leader` keys `OPENROUTER_API_KEY`, `API_SERVER_KEY`, `TELEGRAM_BOT_TOKEN` (and any `TELEGRAM_*` allowlist keys you keep non-secret in values)

- [ ] **Step 1: Write plaintext SopsSecret then encrypt**

Create the file with plaintext stringData first:

```yaml
apiVersion: isindir.github.com/v1alpha3
kind: SopsSecret
metadata:
  name: hermes-leader
  namespace: platform-apps
  annotations:
    argocd.argoproj.io/sync-options: Replace=true
spec:
  secretTemplates:
    - name: hermes-leader
      stringData:
        OPENROUTER_API_KEY: "replace-me"
        API_SERVER_KEY: "replace-me-long-random"
        TELEGRAM_BOT_TOKEN: "replace-me"
```

Encrypt in place (repo `.sops.yaml` supplies recipient):

```bash
devbox run -- sops --encrypt --in-place argocd/apps/hermes-agent/secrets/sopssecret-hermes-leader.enc.yaml
```

Use real sandbox keys when running Task 6; placeholders are fine for the initial commit if the operator will re-encrypt before sync — **prefer encrypting real k3d test secrets** so Task 6 does not block. Never print secrets in the PR body.

- [ ] **Step 2: features.yaml secrets entry**

Append to `argocd/config/features.yaml`:

```yaml
- name: app-hermes-agent-secrets
  enabled: "false"
  autoSync: "true"
  sourceKind: directory
  sourcePath: argocd/apps/hermes-agent/secrets
  namespace: platform-apps
  createNamespace: "false"
  wave: "5"
```

- [ ] **Step 3: Enable on k3d + prod overlays**

`features.k3d.yaml` and `features.prod.yaml` each add:

```yaml
- name: app-hermes-agent-secrets
  enabled: "true"
```

- [ ] **Step 4: Overlay CI**

```bash
devbox run -- bash scripts/check-features-overlays.sh
```

Expected: exit 0.

- [ ] **Step 5: Optional commit**

```bash
git add argocd/apps/hermes-agent/secrets/ argocd/config/features.yaml argocd/config/features.k3d.yaml argocd/config/features.prod.yaml
git commit -m "feat(hermes): SopsSecret and features secrets app"
```

---

### Task 4: Roster ApplicationSet + k3d profile patch

**Files:**
- Create: `argocd/apps/hermes-agent/roster.yaml`
- Create: `argocd/bootstrap/hermes-roster-applicationset.yaml`
- Modify: `argocd/bootstrap/kustomization.yaml`
- Modify: `argocd/profiles/k3d/kustomization.yaml`

**Interfaces:**
- Consumes: roster list elements `{name, role, valueFiles[]}`; chart pin constants
- Produces: Application `hermes-leader` (name = `hermes-{{.name}}` or fixed `hermes-leader`) Synced by Argo

- [ ] **Step 1: Roster file**

`argocd/apps/hermes-agent/roster.yaml`:

```yaml
# ApplicationSet list elements (ADR-029). v1 = leader only.
agents:
  - name: leader
    role: leader
    releaseName: hermes-leader
```

- [ ] **Step 2: ApplicationSet**

Create `argocd/bootstrap/hermes-roster-applicationset.yaml` modelled on `homelab` AS helm branch:

- `metadata.name: hermes-roster`, namespace `argocd`
- `goTemplate: true`, `missingkey=error`
- Generator: `git` files `argocd/apps/hermes-agent/roster.yaml` **or** `list` elements inlined from that file (git files generator that reads `agents` array — if Argo git files generator requires top-level keys per file, prefer **one YAML file per agent** under `argocd/apps/hermes-agent/roster/leader.yaml` instead)

**Preferred (reliable with Argo git-files generator):**

Create `argocd/apps/hermes-agent/roster/leader.yaml`:

```yaml
name: leader
role: leader
releaseName: hermes-leader
enabled: "true"
```

ApplicationSet:

```yaml
apiVersion: argoproj.io/v1alpha1
kind: ApplicationSet
metadata:
  name: hermes-roster
  namespace: argocd
spec:
  goTemplate: true
  goTemplateOptions: ["missingkey=error"]
  syncPolicy:
    preserveResourcesOnDeletion: true
  generators:
    - git:
        repoURL: https://github.com/vymarkov/k8s-homelab.git
        revision: HEAD
        files:
          - path: argocd/apps/hermes-agent/roster/*.yaml
      selector:
        matchLabels:
          enabled: "true"
  template:
    metadata:
      name: "hermes-{{.name}}"
      namespace: argocd
      annotations:
        argocd.argoproj.io/sync-wave: "10"
        k8s-homelab.vymarkov/gitops-toggle: hermes-roster
    spec:
      project: default
      destination:
        server: https://kubernetes.default.svc
        namespace: platform-apps
  templatePatch: |
    spec:
      sources:
        - repoURL: https://jyje.github.io/hermes-agent-helm
          chart: hermes-agent
          targetRevision: "1.23.0"
          helm:
            releaseName: {{ .releaseName | toJson }}
            valueFiles:
              - $values/argocd/apps/hermes-agent/values.yaml
              - $values/argocd/apps/hermes-agent/values-leader.yaml
              - $values/argocd/apps/hermes-agent/values-prod.yaml
        - repoURL: https://github.com/vymarkov/k8s-homelab.git
          targetRevision: HEAD
          ref: values
      syncPolicy:
        automated:
          prune: true
          selfHeal: true
        syncOptions:
          - CreateNamespace=false
          - ServerSideApply=true
```

Note: HTTP helm repoURL may need to be the charts index URL the cluster already accepts; if Argo requires `https://jyje.github.io/hermes-agent-helm` vs OCI, verify with a dry-run Application. Match whatever `helm template` used successfully.

- [ ] **Step 3: k3d patch for profile values**

In `argocd/profiles/k3d/kustomization.yaml`, add a patch on ApplicationSet `hermes-roster` that replaces `values-prod.yaml` with `values-k3d.yaml` in `templatePatch` (same style as features path replace). Use a `test`+`replace` JSON patch on the exact string path inside templatePatch, **or** split templatePatch so the profile valueFile is a single replaceable token.

If JSON-patching go template text is too brittle: generate **two** roster dirs (`roster` shared metadata + valueFile name field `profileValues: values-prod.yaml` in each agent file) and patch the git `path` to `roster-k3d/*.yaml` copies — keep one approach and document it in the PR. **Choose the least brittle option that Task 6 proves.**

- [ ] **Step 4: Register in bootstrap kustomization**

```yaml
resources:
  - applicationset.yaml
  - hermes-roster-applicationset.yaml
```

- [ ] **Step 5: Optional commit**

```bash
git add argocd/bootstrap/ argocd/profiles/k3d/ argocd/apps/hermes-agent/roster/
git commit -m "feat(hermes): roster ApplicationSet for leader release"
```

---

### Task 5: Docs touch-up (ADR implement checklist pointer)

**Files:**
- Modify: `docs/decisions/ADR-029-hermes-agent.md` (point Decision GitOps at `hermes-roster` AS paths actually used)
- Modify: `docs/superpowers/specs/2026-11-07-hermes-agent-team-design.md` if paths diverged

- [ ] **Step 1:** Align ADR Decision § GitOps with the real ApplicationSet file names and Secret/ConfigMap names from Tasks 1–4.
- [ ] **Step 2: Optional commit**

```bash
git commit -am "docs(hermes): align ADR-029 paths with implement layout"
```

---

### Task 6: Live k3d verification (merge gate)

**Files:** none required (ops evidence may go under `artifacts/` if the owner wants; gitignore-friendly)

**Interfaces:** Consumes Tasks 1–4 applied on `k3d-homelab-sandbox`

- [ ] **Step 1: Cluster up**

```bash
just k3d-up
eval "$(just k3d-env)"
kubectl get nodes
```

Expected: context `k3d-homelab-sandbox`, nodes Ready.

- [ ] **Step 2: TF apply (examples/complete only)**

With `.env` / SOPS age available for complete secrets:

```bash
devbox run -- terraform -chdir=examples/complete apply
```

Expected: ConfigMap `hermes-config` in `platform-apps`; Pocket ID client `hermes` created when OIDC enabled.

- [ ] **Step 3: Sync GitOps**

Push branch or point Argo at the implement ref per lab practice. Wait:

```bash
kubectl -n argocd get applications.argoproj.io | rg hermes
kubectl -n platform-apps get pods,pvc,ingress,svc | rg hermes
```

Expected: `hermes-leader` Application Synced/Healthy; PVC Bound 20Gi; pod Running.

- [ ] **Step 4: Doctor / helm test**

```bash
devbox run -- helm test hermes-leader -n platform-apps
# and/or kubectl exec … -- hermes doctor
```

Expected: pass (or document chart-test skip with reason if doctor needs keys already present).

- [ ] **Step 5: Dashboard OIDC + Homepage**

Open Homepage tile → MagicDNS dashboard URL → Pocket ID login as user in `hermes-users`. Measure Tailscale/proxy source and set `dashboard.trustedProxies` if cookies are not Secure; re-sync.

- [ ] **Step 6: API key gate**

```bash
# With key (expect 200-class from a cheap /v1/models or health endpoint per upstream docs)
curl -fsS -H "Authorization: Bearer $API_SERVER_KEY" "https://hermes-api-homelab-sandbox-101.<tailnet>.ts.net/v1/models"
# Without key — expect 401/403
curl -sS -o /dev/null -w "%{http_code}\n" "https://hermes-api-homelab-sandbox-101.<tailnet>.ts.net/v1/models"
```

- [ ] **Step 7: Telegram + OpenRouter smoke**

Message the bot; confirm a model reply. Restart the pod; confirm `HERMES_HOME` session still present (SQLite file or prior chat visible).

- [ ] **Step 8: Mark TODO only after Steps 1–7 pass**

Update `TODO.md` Hermes line to `[x]` **only** when this task passes. Optional commit:

```bash
git commit -am "docs(todo): mark Hermes team deploy done after k3d verify"
```

---

## Self-review (plan vs spec)

| Spec requirement | Task |
| --- | --- |
| jyje chart 1.23.0 + image v0.23.0 | 2, 4 |
| ApplicationSet list roster length 1 | 4 |
| platform-apps | 1–4 |
| Pocket ID public OIDC + hermes-users | 1, 6 |
| Telegram + OpenRouter + API 8642 | 2, 3, 6 |
| 20Gi PVC SQLite; no CNPG | 2; ADR-030 |
| Homepage Tools tile | 2, 6 |
| k3d + prod overlays on | 3, 4 |
| k3d live proof gate | 6 |
| No members / Webapp / RWX / DinD | Global + values `team.enabled: false` |

Placeholder scan: none intentional; chart key paths must be confirmed in Task 2 Step 1 against the real chart values schema.
