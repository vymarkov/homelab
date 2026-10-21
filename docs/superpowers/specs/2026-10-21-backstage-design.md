# Design: Backstage developer portal, stage 1 (ADR-018)

- **Date:** 2026-10-21
- **Status:** design approved by Vitaly on 2026-10-21; not implemented
- **Repo / base:** `vymarkov/k8s-homelab`, `master` @ `7786578`
- **Related:** ADR-002, ADR-003, ADR-005, ADR-006, ADR-007 (Coder pattern
  copied here), ADR-009 (Coder GitHub App, kept separate), ADR-011 (GHCR
  image workflow), ADR-016 (reserved: `gitops_revision`), ADR-018 (decision
  record for this work)
- **Process:** superpowers `brainstorming` → this spec → `writing-plans` →
  implement PR (Coder commits; Code Reviewer reviews) → `terraform-skill`
  check of the TF part
- **Location:** this file and `docs/decisions/ADR-018-backstage.md` land
  together in the implement PR.

## 1. Goal

A working Backstage on the homelab cluster that:

1. is reachable only on the tailnet at `https://backstage${ts_suffix}.<tailnet>.ts.net`;
2. signs users in with Pocket ID, and only members of `backstage-users`;
3. shows this repo (`k8s-homelab`) in the catalog, with working
   **Open in Coder** and **Open in Codespaces** links;
4. stores its state in the shared CNPG cluster;
5. keeps every secret out of Git plaintext.

Load: one human user (Vitaly), one replica, one catalog file. Nothing in this
spec is sized for more.

## 2. Current state (master @ 7786578)

| Piece | Where | Used how |
| --- | --- | --- |
| MagicDNS suffix | `terraform/locals.tf` `local.ts_suffix` | `""` on prod, `-sandbox` on k3d / DR |
| Tailscale hairpin annotation | `terraform/locals.tf` `local.tailscale_ingress_annotations` | every TF Ingress |
| Coder URL / ConfigMap / Ingress | `terraform/coder.tf` | pattern copied in §4.3 |
| Pocket ID URL | `terraform/pocket-id.tf` `local.pocket_id_app_url` | issuer for §4.4 |
| Pocket ID clients | `terraform/pocketid-oidc.tf` | pattern copied in §4.4 |
| CNPG roles | `argocd/platform/cnpg-cluster/values.yaml` `cluster.roles` | add `backstage` |
| Role SopsSecret | `argocd/coder/sopssecret-postgresql-coder-role.enc.yaml` | shape copied in §4.6 |
| App toggles | `argocd/config/features.yaml` | add 3 entries |
| GHCR workflow | `.github/workflows/devcontainer-prebuild.yml` | shape copied in §4.2 |
| Coder template | `coder/templates/kubernetes/` (name `kubernetes`, param `git_repo`) | link in §4.8 |
| CNPG backups | `argocd/platform/cnpg-cluster/values.yaml` `backups.enabled: false` | no backup today (see §7) |

## 3. Files

| # | File | New / changed |
| --- | --- | --- |
| 1 | `backstage/` (create-app output, edited per §4.1) | new |
| 2 | `.github/workflows/backstage-image.yml` | new |
| 3 | `terraform/backstage.tf` | new |
| 4 | `terraform/variables.tf` (`backstage_enabled`) | changed |
| 5 | `terraform/pocketid-oidc.tf` (group, client, Secret) | changed |
| 6 | `examples/complete/main.tf` (`backstage_enabled = true`) | changed |
| 7 | `argocd/platform/cnpg-cluster/values.yaml` (role `backstage`) | changed |
| 8 | `argocd/backstage/sopssecret-postgresql-backstage-role.enc.yaml` | new |
| 9 | `argocd/apps/backstage/secrets/sopssecret-backstage.enc.yaml` | new |
| 10 | `argocd/apps/backstage/values.yaml` | new |
| 11 | `argocd/config/features.yaml` (3 entries, all `enabled: "false"`) | changed |
| 12 | `catalog-info.yaml` (repo root) | new |
| 13 | `docs/decisions/ADR-018-backstage.md`, this spec | new |

`terraform-dr/` is **not** wired: `backstage_enabled` defaults to `false`, and
DR does not need a portal.

## 4. Design

### 4.1 App source (`backstage/`)

```bash
npx @backstage/create-app@0.9.3 --path backstage   # app name: backstage
```

Edits, and nothing else:

1. `packages/backend/src/index.ts`
   - add `backend.add(import('@backstage/plugin-auth-backend-module-oidc-provider'));`
   - remove `@backstage/plugin-auth-backend-module-guest-provider`
   - remove `@backstage/plugin-kubernetes-backend`
   - matching `package.json` dependency changes in `packages/backend`
2. `packages/app/package.json`: remove `@backstage/plugin-kubernetes`
   (the new frontend system discovers installed plugins, so removing the
   package removes the plugin).
3. `packages/app/src/modules/auth.tsx` (new), registered in `App.tsx`
   `features`. It follows the Backstage OIDC guide for the new frontend
   system (https://backstage.io/docs/auth/oidc/):
   - `pocketIdAuthApiRef` = `createApiRef<OpenIdConnectApi & ProfileInfoApi & BackstageIdentityApi & SessionApi>().with({ id: 'auth.pocket-id' })`
   - `ApiBlueprint` → `OAuth2.create({ provider: { id: 'oidc', title: 'Pocket ID', icon: () => null }, defaultScopes: ['openid', 'profile', 'email'], environment: configApi.getOptionalString('auth.environment'), … })`.
     `provider.id` **must** stay `oidc`.
   - `SignInPageBlueprint` → `<SignInPage provider={{ id: 'pocket-id-auth-provider', title: 'Pocket ID', message: 'Sign in using Pocket ID', apiRef: pocketIdAuthApiRef }} />`
4. `app-config.production.yaml`, replaced with:

```yaml
app:
  baseUrl: ${BACKSTAGE_BASE_URL}
backend:
  baseUrl: ${BACKSTAGE_BASE_URL}
  listen: ':7007'
  cors:
    origin: ${BACKSTAGE_BASE_URL}
  database:
    client: pg
    # connection.database stays unset: each plugin gets backstage_plugin_<id>.
    connection:
      host: postgresql-rw.postgresql.svc.cluster.local
      port: 5432
      user: backstage
      password: ${POSTGRES_PASSWORD}
    knexConfig:
      pool: { min: 0, max: 3 }
integrations:
  github:
    - host: github.com
      token: ${GITHUB_TOKEN}
auth:
  environment: production
  session:
    secret: ${AUTH_SESSION_SECRET}
  providers:
    oidc:
      production:
        metadataUrl: ${AUTH_OIDC_METADATA_URL}
        clientId: ${AUTH_OIDC_CLIENT_ID}
        clientSecret: ${AUTH_OIDC_CLIENT_SECRET}
        prompt: auto
        signIn:
          resolvers:
            - resolver: emailMatchingUserEntityProfileEmail
catalog:
  locations: []   # set in Helm values (§4.7) so a test branch can override it
```

   `app-config.yaml` (the dev file) keeps the scaffold defaults except
   `auth.providers.guest`, which is removed. Arrays in later config files
   replace earlier ones, so the empty production `catalog.locations` drops
   the scaffold's example entities, and the chart ConfigMap (loaded last)
   sets the real one.

   `pool.max: 3` keeps Backstage at about 3 × (number of plugin databases,
   about 11) ≈ 33 connections or fewer. CNPG `max_connections` is 100 and is
   shared with Atuin, Pocket ID and Coder.
5. `backstage.json` keeps the version create-app wrote (Backstage 1.56.x).

### 4.2 Image workflow (`.github/workflows/backstage-image.yml`)

Same shape as `devcontainer-prebuild.yml`, single architecture:

```yaml
name: Build Backstage image
on:
  push:
    branches: [master]
    paths: ["backstage/**", ".github/workflows/backstage-image.yml"]
  workflow_dispatch:
permissions:
  contents: read
  packages: write
jobs:
  build:
    runs-on: ubuntu-24.04
    timeout-minutes: 45
    defaults:
      run:
        working-directory: backstage
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-node@v4
        with:
          node-version: 24          # matches node:24-trixie-slim in the scaffold Dockerfile
      - run: corepack enable
      - run: yarn install --immutable
      - run: yarn tsc
      - run: yarn build:backend
      - name: Image tag
        id: meta
        run: echo "tag=sha-${GITHUB_SHA::7}" >> "$GITHUB_OUTPUT"
      - uses: docker/setup-buildx-action@v3
      - uses: docker/login-action@v3
        with:
          registry: ghcr.io
          username: ${{ github.repository_owner }}
          password: ${{ secrets.GITHUB_TOKEN }}
      - uses: docker/build-push-action@v6
        with:
          context: backstage
          file: backstage/packages/backend/Dockerfile
          platforms: linux/amd64
          push: true
          tags: ghcr.io/vymarkov/backstage:${{ steps.meta.outputs.tag }}
```

- `shortcut:` amd64 only. The Talos and Hetzner nodes are x86. Add a native
  arm64 job (ADR-011 matrix) only if a node turns out to be arm64.
- Tag = `sha-<7-char short SHA>`, the same rule as the devcontainer
  workflow. Never overwritten, never `latest`.
- `GITHUB_TOKEN` is enough because Actions creates the package (the
  ADR-011 `GHCR_TOKEN` workaround exists only because that package was first
  pushed by a user PAT).
- Package visibility: **public** (decided by Vitaly, 2026-10-21). Set it
  once in the GitHub UI after the first push. The image holds only code and
  `${…}` placeholders, so no pull secret is needed.

### 4.3 Terraform: `terraform/backstage.tf` and variable

```hcl
variable "backstage_enabled" {
  description = "Backstage namespace, public ConfigMap and Tailscale Ingress (ADR-018)"
  type        = bool
  default     = false
}
```

```hcl
# Backstage public URL surface (ADR-018) — TF-owned namespace, ConfigMap, Tailscale Ingress.
# Workload (Helm) stays Argo Application app-backstage.
locals {
  backstage_namespace = "backstage"
  backstage_ts_host   = "backstage${local.ts_suffix}"
  backstage_url       = "https://${local.backstage_ts_host}.${var.tailnet_network_name}.ts.net"
  backstage_service   = "backstage" # = fullnameOverride in argocd/apps/backstage/values.yaml
  backstage_port      = 7007
}

resource "kubernetes_namespace_v1" "backstage" {
  count = var.backstage_enabled ? 1 : 0
  metadata { name = local.backstage_namespace }
}

resource "kubernetes_config_map_v1" "backstage_public" {
  count = var.backstage_enabled ? 1 : 0
  metadata {
    name      = "backstage-public"
    namespace = kubernetes_namespace_v1.backstage[0].metadata[0].name
  }
  data = {
    BACKSTAGE_BASE_URL     = local.backstage_url
    AUTH_OIDC_METADATA_URL = "${local.pocket_id_app_url}/.well-known/openid-configuration"
  }
}

resource "kubernetes_ingress_v1" "backstage_tailscale" {
  count = var.backstage_enabled ? 1 : 0
  metadata {
    name        = "backstage"
    namespace   = kubernetes_namespace_v1.backstage[0].metadata[0].name
    annotations = local.tailscale_ingress_annotations
  }
  spec {
    ingress_class_name = "tailscale"
    tls { hosts = [local.backstage_ts_host] }
    rule {
      http {
        path {
          path      = "/"
          path_type = "Prefix"
          backend {
            service {
              name = local.backstage_service
              port { number = local.backstage_port }
            }
          }
        }
      }
    }
  }
  depends_on = [kubernetes_config_map_v1.backstage_public]
}

output "backstage_url" {
  description = "Backstage base URL (Tailscale MagicDNS)"
  value       = var.backstage_enabled ? local.backstage_url : null
}
```

`examples/complete/main.tf`: add `backstage_enabled = true` next to the
Coder flags.

### 4.4 Terraform: Pocket ID Layer 3 (`terraform/pocketid-oidc.tf`)

```hcl
resource "pocketid_group" "backstage_users" {
  count         = var.pocketid_oidc_enabled && var.backstage_enabled ? 1 : 0
  name          = "backstage-users"
  friendly_name = "Backstage users"
}

resource "pocketid_client" "backstage" {
  count        = var.pocketid_oidc_enabled && var.backstage_enabled ? 1 : 0
  name         = "Backstage"
  client_id    = "backstage"
  is_public    = false
  pkce_enabled = true # Backstage's openid-client strategy sends S256 PKCE by default
  callback_urls       = ["${local.backstage_url}/api/auth/oidc/handler/frame"]
  allowed_user_groups = [pocketid_group.backstage_users[0].id]
}

# ADR-005 exception (same as Secret/coder-oidc): OIDC client secret seeded by TF.
resource "kubernetes_secret_v1" "backstage_oidc" {
  count = var.pocketid_oidc_enabled && var.backstage_enabled ? 1 : 0
  metadata {
    name      = "backstage-oidc"
    namespace = kubernetes_namespace_v1.backstage[0].metadata[0].name
  }
  data = {
    client_id     = pocketid_client.backstage[0].id
    client_secret = pocketid_client.backstage[0].client_secret
  }
}
```

No `output` for the client id or secret: the cluster Secret is the only
consumer.

### 4.5 CNPG role (`argocd/platform/cnpg-cluster/values.yaml`)

```yaml
    - name: backstage
      ensure: present
      login: true
      createdb: true        # ADR-018 §4: Backstage creates backstage_plugin_* itself
      inherit: true
      connectionLimit: -1
      passwordSecret:
        name: postgresql-backstage-role
```

No `Database` CR (ADR-018 Decision §4). The comment line above `roles:`
("atuin / pocket-id / coder Database CRs live under argocd/*/") gains
"backstage has none (CREATEDB)".

### 4.6 SopsSecrets

Both are encrypted with the repo's `.sops.yaml` rule for `argocd/.+\.enc\.yaml$`
(age recipient `age1szps…k05rd`, `encrypted_regex: ^(data|stringData)$`).

`argocd/backstage/sopssecret-postgresql-backstage-role.enc.yaml` (namespace
`postgresql`, same shape as the coder role):

```yaml
apiVersion: isindir.github.com/v1alpha3
kind: SopsSecret
metadata:
  name: postgresql-backstage-role
  namespace: postgresql
  annotations:
    argocd.argoproj.io/sync-options: Replace=true
spec:
  secretTemplates:
    - name: postgresql-backstage-role
      type: kubernetes.io/basic-auth
      labels:
        cnpg.io/reload: "true"
      stringData:
        username: backstage
        password: <openssl rand -base64 32>
```

`argocd/apps/backstage/secrets/sopssecret-backstage.enc.yaml` (namespace
`backstage`):

```yaml
apiVersion: isindir.github.com/v1alpha3
kind: SopsSecret
metadata:
  name: backstage
  namespace: backstage
  annotations:
    argocd.argoproj.io/sync-options: Replace=true
spec:
  secretTemplates:
    - name: backstage-env
      stringData:
        POSTGRES_PASSWORD: <same value as the role password>
        AUTH_SESSION_SECRET: <openssl rand -base64 32>
        GITHUB_TOKEN: "<fine-grained PAT; repo vymarkov/k8s-homelab only; Contents read, Metadata read>"
```

The DB password lives in two SopsSecrets because they are in two namespaces.
Coder does the same (`postgresql-coder-role` + `coder-db-url`).

### 4.7 Helm values (`argocd/apps/backstage/values.yaml`)

```yaml
# Backstage (ADR-018). Argo Application app-backstage, chart backstage 2.10.2.
# URL + OIDC metadata from TF ConfigMap backstage-public; OIDC client from
# TF Secret backstage-oidc; DB password, session secret, GitHub PAT from
# SopsSecret backstage-env. Tailscale Ingress is Terraform-owned.
# Argo's release name is the Application name (app-backstage); pin the
# Service name so the TF Ingress (local.backstage_service) matches.
fullnameOverride: backstage
backstage:
  replicas: 1
  image:
    registry: ghcr.io
    repository: vymarkov/backstage
    tag: sha-XXXXXXX        # set from the first CI run
  # The chart replaces the image CMD with these args, so the image's
  # app-config files must be listed again (the chart then appends its
  # app-config-from-configmap.yaml from `appConfig` below).
  args:
    - --config
    - app-config.yaml
    - --config
    - app-config.production.yaml
  extraEnvVarsCM:
    - backstage-public
  extraEnvVarsSecrets:
    - backstage-env
  extraEnvVars:
    - name: AUTH_OIDC_CLIENT_ID
      valueFrom:
        secretKeyRef: { name: backstage-oidc, key: client_id }
    - name: AUTH_OIDC_CLIENT_SECRET
      valueFrom:
        secretKeyRef: { name: backstage-oidc, key: client_secret }
  # Estimate for one user, not measured: Node backend ~300-500 MiB RSS.
  resources:
    requests: { cpu: 100m, memory: 512Mi }
    limits: { cpu: "1", memory: 1Gi }
  # First start runs migrations for every plugin database.
  startupProbe:
    httpGet: { path: /.backstage/health/v1/liveness, port: 7007 }
    periodSeconds: 10
    failureThreshold: 30
  # Rendered into a ConfigMap and passed as the last --config, so it wins.
  # The k3d throwaway branch (§6) changes `master` here to its own name.
  appConfig:
    catalog:
      locations:
        - type: url
          target: https://github.com/vymarkov/k8s-homelab/blob/master/catalog-info.yaml
          rules:
            - allow: [Component, User]
ingress:
  enabled: false
postgresql:
  enabled: false
service:
  type: ClusterIP
```

### 4.8 `catalog-info.yaml` (repo root)

```yaml
apiVersion: backstage.io/v1alpha1
kind: Component
metadata:
  name: k8s-homelab
  description: Homelab Kubernetes infrastructure (Terraform, Argo CD, Talos, k3s)
  links:
    - title: Open in Coder
      icon: dashboard
      url: https://coder.tailc64409.ts.net/templates/kubernetes/workspace?param.git_repo=https%3A%2F%2Fgithub.com%2Fvymarkov%2Fk8s-homelab.git&mode=auto
    - title: Open in Codespaces
      icon: github
      url: https://codespaces.new/vymarkov/k8s-homelab
spec:
  type: service
  lifecycle: production
  owner: user:default/vymarkov
---
apiVersion: backstage.io/v1alpha1
kind: User
metadata:
  name: vymarkov
spec:
  profile:
    displayName: Vitaly Markov
    email: vitaly@lazyorange.xyz   # must equal the Pocket ID user email
  memberOf: []
```

The Coder link uses the prod host. The file is the same on every cluster
(ADR-018 Consequences).

### 4.9 `argocd/config/features.yaml`

```yaml
# Backstage (ADR-018). Role SopsSecret (no Database CR — role has CREATEDB).
- name: app-backstage-database
  enabled: "false"
  autoSync: "false"
  sourceKind: directory
  sourcePath: argocd/backstage
  namespace: postgresql
  wave: "4"

- name: app-backstage-secrets
  enabled: "false"
  autoSync: "false"
  sourceKind: directory
  sourcePath: argocd/apps/backstage/secrets
  namespace: backstage
  createNamespace: "false"
  wave: "5"

- name: app-backstage
  enabled: "false"
  autoSync: "false"
  sourceKind: helm
  chartRepo: https://backstage.github.io/charts
  chart: backstage
  chartVersion: "2.10.2"
  valuesPath: argocd/apps/backstage
  valueFile: values.yaml
  namespace: backstage
  createNamespace: "false"
  wave: "10"
```

## 5. Rollout

1. **Image:** run the workflow with `workflow_dispatch` on the PR branch
   (push triggers only on `master`). Put the resulting `sha-*` tag into
   `argocd/apps/backstage/values.yaml` on the branch.
2. **k3d test** (§6) on the PR branch.
3. **Merge** only with Vitaly's explicit approval in chat.
4. **Prod:** Vitaly sets `backstage_enabled = true` in
   `terraform/terraform.enc.tfvars` and applies `terraform/` (namespace,
   ConfigMap, Ingress, Pocket ID group + client + Secret).
5. Add Vitaly to `backstage-users` in Pocket ID and mark his email
   **verified** (admin UI, user edit; DTO field `emailVerified`).
6. One commit flips the three entries to `enabled: "true"`, `autoSync: "true"`.

## 6. Verification (k3d, Vitaly's machine only)

Where: k3d inside `homelab-cursor-agent-prod-0`. Never a cloud agent.

Pre-steps:

- The k3d sandbox must first be recreated with `--snapshotter=native`
  (pending decision and separate PR).
- `just k3d-up` → `eval "$(just k3d-env)"` → `just provision` from the PR
  branch checkout. `examples/complete` applies `backstage_enabled = true`.
- Argo on k3d reads `master` `HEAD`. Until ADR-016 (`gitops_revision`) exists,
  point it at a throwaway branch `archy/adr-018-k3d` (PR branch + one commit
  that sets the three entries `enabled: "true"` and points the catalog
  location in `argocd/apps/backstage/values.yaml` at that branch): turn off auto-sync on
  `root`, then patch ApplicationSet `homelab` (git generator `revision` and
  both template `targetRevision`s) to that branch. Delete the branch after.
- Sandbox Pocket ID (`pocket-id-sandbox`): user A in `backstage-users` with
  email verified and equal to the `User` entity email; user B not in the
  group.

Checks (each must pass):

| # | Check | Command / action | Expected |
| --- | --- | --- | --- |
| 1 | Role exists with CREATEDB | `kubectl -n postgresql exec postgresql-1 -- psql -U postgres -tc "select rolcreatedb from pg_roles where rolname='backstage'"` | `t` |
| 2 | Apps healthy | `kubectl -n argocd get applications app-backstage app-backstage-secrets app-backstage-database` | `Synced` / `Healthy` |
| 3 | Pod ready | `kubectl -n backstage get pods` | `1/1 Running`, 0 restarts after startup |
| 4 | Plugin databases created | `kubectl -n postgresql exec postgresql-1 -- psql -U postgres -tc "select datname from pg_database where datname like 'backstage_plugin_%'"` | several rows |
| 5 | Pods reach Pocket ID | `kubectl -n backstage run t --rm -it --image=curlimages/curl --restart=Never -- curl -sS -o /dev/null -w '%{http_code}' https://pocket-id-sandbox.<tailnet>.ts.net/.well-known/openid-configuration` | `200` |
| 6 | Member signs in | browser → `https://backstage-sandbox.<tailnet>.ts.net` → "Sign in using Pocket ID" as user A | signed in as `user:default/vymarkov` |
| 7 | Non-member refused | same as user B | Pocket ID "You are not allowed to access this service"; no Backstage session |
| 8 | No guest | sign-in page | only the Pocket ID option |
| 9 | Catalog | Catalog page | `k8s-homelab` Component, owner `vymarkov` |
| 10 | Links | open both links on the entity page | Coder create page for template `kubernetes` with `git_repo` filled; `codespaces.new` page for the repo |
| 11 | Secrets encrypted | `rg -L 'ENC\[AES256_GCM' argocd/backstage/*.enc.yaml argocd/apps/backstage/secrets/*.enc.yaml` | no file listed (every file has encrypted values) |

Rerun 2, 3, 6–10 on prod after §5 step 6.

## 7. Out of scope

- Stage 2 plugins (GitHub Actions, Coder plugin, Codespaces plugin, GitHub
  discovery): ADR-018 Future.
- CNPG backups. `backups.enabled` is `false` for the whole cluster today.
  Backstage data can be rebuilt from Git (catalog) plus sign-in, so nothing
  extra is needed for stage 1.
- TechDocs and Scaffolder templates. Both stay at scaffold defaults and are
  not configured.
- Teardown. If Backstage is removed: disable the entries, set
  `backstage_enabled = false`, then drop the `backstage_plugin_*` databases
  and the role by hand.

## 8. Not verified (check during implement)

1. CNPG `pg_hba` accepts non-TLS password logins from pods (Coder's
   connection string is encrypted, so its `sslmode` is unknown). If not, add
   `ssl: { rejectUnauthorized: false }` or the CNPG CA.
2. k3d `ts.net` DNS: the forward is TF-owned only on Talos
   (`terraform-talos/coredns.tf`). Check 5 shows whether k3d needs its own
   CoreDNS forward.
3. The live Coder template is named `kubernetes` (it is pushed by CLI;
   `coderd_template` is commented out in `terraform/coder-workspaces.tf`).
4. Coder's legacy `/templates/<name>/workspace` route still works (no org
   in the path).
