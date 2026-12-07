# Design: Backstage developer portal, stage 1 (ADR-018)

- **Date:** 2026-10-21
- **Status:** design approved by the owner on 2026-10-21; implemented in PR #47
  (disabled); enable commit turns GitOps on (`sha-de44643`; role SopsSecret
  follows in a later commit)
- **Repo / base:** `vymarkov/k8s-homelab`, `master` @ `96d393c` (after #42:
  Homepage + Reloader)
- **Related:** ADR-002, ADR-003, ADR-005, ADR-006, ADR-007 (Coder pattern
  copied here), ADR-009 (Coder GitHub App, kept separate), ADR-011 (GHCR
  image workflow), ADR-013 (Homepage tiles), ADR-015 (Reloader, not used
  here), ADR-016 (reserved: `gitops_revision`), ADR-018 (decision record)
- **Process:** superpowers `brainstorming` → this spec → implementation in
  the same PR #47 (owner, 2026-10-21) with `terraform-skill` and
  `ponytail-review`; Code Reviewer reviews; enable PR after merge (§3, §5)

## 1. Goal

A working Backstage on the homelab cluster that:

1. is reachable only on the tailnet at `https://backstage${ts_suffix}.<tailnet>.ts.net`;
2. signs users in with Pocket ID, and only members of `backstage-users`;
3. shows this repo (`k8s-homelab`) in the catalog, with working
   **Open in Coder** and **Open in Codespaces** links;
4. stores its state in the shared CNPG cluster;
5. keeps every secret out of Git plaintext.

Load: one human user (owner), one replica, one catalog file. Nothing in this
spec is sized for more.

## 2. Current state (master @ 96d393c)

| Piece | Where | Used how |
| --- | --- | --- |
| MagicDNS suffix | `terraform/locals.tf` `local.ts_suffix` | `""` on prod, `-sandbox` on k3d / DR |
| Tailscale hairpin annotation | `terraform/locals.tf` `local.tailscale_ingress_annotations` | every TF Ingress |
| Homepage tiles | `terraform/locals.tf` `local.homepage_annotations` | merged into each TF Ingress (ADR-013) |
| Reloader | `argocd/platform/reloader/values.yaml` | scoped to `homepage`; not extended (§4.7) |
| Coder URL / ConfigMap / Ingress | `terraform/coder.tf` | pattern copied in §4.3 |
| Pocket ID URL | `terraform/pocket-id.tf` `local.pocket_id_app_url` | issuer for §4.4 |
| Pocket ID clients | `terraform/pocketid-oidc.tf` | pattern copied in §4.4 |
| CNPG roles | `argocd/platform/cnpg-cluster/values.yaml` `cluster.roles` | add `backstage` (enable commit) |
| Role SopsSecret | `argocd/coder/sopssecret-postgresql-coder-role.enc.yaml` | shape copied in §4.6 |
| App toggles | `argocd/config/features.yaml` | add 3 entries (2 in the PR, 1 in the enable commit) |
| Offline checks | `.github/workflows/homepage-checks.yaml` | runs `scripts/check-backstage.sh` too |
| Coder template | `coder/templates/kubernetes/` (name `kubernetes`, param `git_repo`) | link in §4.8 |
| CNPG backups | `argocd/platform/cnpg-cluster/values.yaml` `backups.enabled: false` | no backup today (see §7) |

## 3. Files

**PR #47** (nothing enabled, no CNPG role):

| # | File | New / changed |
| --- | --- | --- |
| 1 | `backstage/` (create-app 0.9.3 output, edited per §4.1, incl. `Dockerfile`, `justfile`) | new |
| 2 | `.github/workflows/backstage-image.yml` | new |
| 3 | `terraform/backstage.tf` | new |
| 4 | `terraform/variables.tf` (`backstage_enabled`) | changed |
| 5 | `terraform/locals.tf` (`homepage_annotations["backstage"]`) | changed |
| 6 | `terraform/pocketid-oidc.tf` (group, client, Secret) | changed |
| 7 | `examples/complete/main.tf` (`backstage_enabled = true`) | changed |
| 8 | `argocd/apps/backstage/secrets/sopssecret-backstage.enc.yaml` | new |
| 9 | `argocd/apps/backstage/values.yaml` (tag placeholder `sha-XXXXXXX`) | new |
| 10 | `argocd/config/features.yaml` (`app-backstage-secrets`, `app-backstage`, both `enabled: "false"`) | changed |
| 11 | `catalog-info.yaml` (repo root) | new |
| 12 | `scripts/check-backstage.sh` + step in `.github/workflows/homepage-checks.yaml` | new / changed |
| 13 | `justfile` (`import 'backstage/justfile'`) | changed |
| 14 | `docs/oidc-pocket-id.md` (Backstage client) | changed |

**Enable commit** (its own PR after merge and prod `terraform apply`; the
same content, with the locally built tag, is what the k3d throwaway branch
adds, §6):

| # | File | Change |
| --- | --- | --- |
| E1 | `argocd/platform/cnpg-cluster/values.yaml` | add role `backstage` (§4.5) |
| E2 | `argocd/backstage/sopssecret-postgresql-backstage-role.enc.yaml` | new (§4.6; already encrypted, kept out of the PR) |
| E3 | `argocd/config/features.yaml` | add `app-backstage-db-role`; all three entries `enabled: "true"`, `autoSync: "true"` |
| E4 | `argocd/apps/backstage/values.yaml` | `tag` → image pushed from `master` |

The role (E1) and its Secret (E2) never exist apart on `master`;
`scripts/check-backstage.sh` enforces it. It also fails when `app-backstage`
is enabled with a non-`sha-[0-9a-f]{7}` tag, and always when `GITHUB_TOKEN`
is in the app SopsSecret (key names are plaintext, so no decryption) or
`backstage-github` is missing from `extraEnvVarsSecrets`. `just
backstage-check` runs it.

`examples/disaster-recovery/` is **not** wired: `backstage_enabled` defaults to `false`, and
DR does not need a portal.

## 4. Design

### 4.1 App source (`backstage/`)

```bash
npx @backstage/create-app@0.9.3 --path backstage   # app name: backstage → Backstage 1.56.0
```

Scope: catalog + OIDC sign-in + app shell. Edits, and nothing else:

1. `packages/backend/src/index.ts` adds exactly `app-backend`,
   `auth-backend`, `auth-backend-module-oidc-provider` (0.4.22),
   `catalog-backend`, `catalog-backend-module-logs`.
   `packages/backend/package.json` keeps `backend-defaults`, `config`,
   `plugin-app-backend`, `plugin-auth-backend`, `plugin-auth-node`,
   `plugin-catalog-backend`, `plugin-catalog-backend-module-logs`, `pg`,
   `node-gyp`, `app`; adds the OIDC module; moves `better-sqlite3` to
   devDependencies (dev config only); drops the rest (guest and GitHub auth
   providers, scaffolder + modules, kubernetes, MCP actions, notifications,
   permission backend + allow-all policy + permission libs, proxy, search +
   engines/collators, signals, techdocs, user-settings-backend).
2. `packages/app/package.json` drops `plugin-api-docs`,
   `plugin-app-visualizer`, `plugin-auth`, `plugin-catalog-graph`,
   `plugin-catalog-import`, `plugin-home`, `plugin-home-react`,
   `plugin-kubernetes`, `plugin-notifications`, `plugin-scaffolder`,
   `plugin-search`, `plugin-signals`, `plugin-techdocs`,
   `plugin-techdocs-module-addons-contrib`,
   `plugin-app-module-user-settings`; adds `core-app-api` (for `OAuth2`).
   The new frontend system discovers installed plugins (`app.packages: all`),
   so removing a package removes the plugin. `App.tsx` drops `homeModule`;
   `modules/nav/Sidebar.tsx` drops the Search group, notifications and the
   home / scaffolder / app-visualizer nav items.
3. `packages/app/src/modules/auth.tsx` (new), registered in `App.tsx`
   `features`, follows https://backstage.io/docs/auth/oidc/ (new frontend
   system): `pocketIdAuthApiRef` (`auth.pocket-id`), an `ApiBlueprint` with
   `OAuth2.create({ provider: { id: 'oidc', … } })` (`provider.id` **must**
   stay `oidc`), and a `SignInPageBlueprint` with the single provider
   "Sign in using Pocket ID".
4. `app-config.production.yaml`: every host, URL and secret from env
   (`BACKSTAGE_BASE_URL`, `AUTH_OIDC_*`, `POSTGRES_PASSWORD`,
   `AUTH_SESSION_SECRET`, `GITHUB_TOKEN`); `backend.database` = `pg` on
   `postgresql-rw.postgresql.svc.cluster.local:5432`, user `backstage`,
   `connection.database` **unset** (each plugin gets
   `backstage_plugin_<id>`), `knexConfig.pool.max: 3`;
   `permission.enabled: false`; OIDC `production` env with resolver
   `emailMatchingUserEntityProfileEmail`; `catalog.locations: []` (set in
   Helm values, §4.7). `app-config.yaml` (dev) replaces the guest provider
   with the same env-driven OIDC provider (`development` env), drops the
   blocks of removed plugins and the `examples/template` location, and sets
   `permission.enabled: false`. Arrays in later config files replace earlier
   ones, so the empty production `catalog.locations` drops the example
   entities, and the chart ConfigMap (loaded last) sets the real one.

   `pool.max: 3` keeps Backstage at 3 × 3 plugin databases (`app`, `auth`,
   `catalog`) = 9 connections or fewer. The role's `connectionLimit: 40`
   (§4.5) is the hard cap and leaves room for stage 2 plugins. CNPG
   `max_connections` is 100 and is shared with Atuin, Pocket ID and Coder.
5. Also removed: `packages/app/e2e-tests/` + `playwright.config.ts` (the test
   clicks the guest "Enter" button), the scaffold's own `catalog-info.yaml`,
   `examples/template/`.
6. **`backstage/Dockerfile`**: the multi-stage build from the Backstage docs
   (skeleton → `yarn install --immutable` + `yarn tsc` + backend build →
   runtime with `yarn workspaces focus --all --production`, user `node`,
   `node:24-trixie-slim`). It replaces the scaffold's host-build
   `packages/backend/Dockerfile`, so CI and a local build for k3d need only
   Docker (the k3d worker runs Docker-in-Docker, where bind-mounting a host
   build is unreliable). `.dockerignore` is the multi-stage variant.
7. `backstage/justfile` (imported by the root `justfile`):
   `just backstage-image [tag]` builds `ghcr.io/vymarkov/backstage:<tag>`
   (default `sha-<HEAD 7>`, refuses a dirty `backstage/`), and
   `just backstage-k3d-import [tag]` runs `k3d image import` into
   `$K3D_CLUSTER_NAME` (default `homelab-sandbox`), and `just
   backstage-check` runs `scripts/check-backstage.sh` (§5 step 6).

### 4.2 Image workflow (`.github/workflows/backstage-image.yml`)

- Triggers: `pull_request` and `push` to `master`, both on
  `backstage/**` and the workflow file. No `workflow_dispatch` (only usable
  once the file is on the default branch).
- Two jobs. Workflow-level `permissions: contents: read`; only `publish`
  adds `packages: write`.
- **PR runs (job `build`) build and never push** (no registry login, no
  packages scope): unreviewed code and Dependabot PRs (read-only token) never
  publish the public package, and fork PRs need no special case.
- **Push to `master` (job `publish`)** logs in with `GITHUB_TOKEN` and pushes
  `ghcr.io/vymarkov/backstage:sha-<7>` (`GITHUB_SHA` on master). Never
  `latest`. GHCR tags are mutable; the workflow never reuses a `sha-*` tag,
  so "immutable" is a convention. A `values.yaml`-only change does not match
  the paths filter, so bumping the tag does not rebuild.
- `shortcut:` amd64 only (Talos and Hetzner nodes are x86). Actions are
  pinned by tag and base images are not pinned by digest, like the repo's
  other workflows and images.
- `GITHUB_TOKEN` is enough because Actions creates the package. PAT-created
  packages (the old ADR-011 `k8s-homelab` images) need repo **Write** on
  Package settings → Manage Actions access; workflows do not use
  `GHCR_TOKEN`. Package visibility: **public** (owner,
  2026-10-21); set it once in the GitHub UI after the first push.
- **Blocked today:** GitHub Actions does not run jobs on this account. This
  blocks the prod rollout (§5), not the k3d test (§6).

### 4.3 Terraform: `terraform/backstage.tf`, variable, Homepage tile

`variable "backstage_enabled"` (bool, default `false`). `backstage.tf`
mirrors `coder.tf` without the namespace: locals `backstage_ts_host`
(`backstage${ts_suffix}`), `backstage_url`, `backstage_service = "backstage"`
(= `fullnameOverride`), `backstage_port = 7007`; count-gated
`kubernetes_config_map_v1.backstage_public`
(`BACKSTAGE_BASE_URL`, `AUTH_OIDC_METADATA_URL =
"${local.pocket_id_app_url}/.well-known/openid-configuration"`) and
`kubernetes_ingress_v1.backstage_tailscale` (class `tailscale`, TLS host,
annotations `merge(local.tailscale_ingress_annotations,
local.homepage_annotations["backstage"])`); output `backstage_url`.

`locals.tf` gets `homepage_annotations.backstage` (name `Backstage`, group
`Platform`, icon `backstage.png`, href = Backstage URL, `pod-selector =
app.kubernetes.io/instance=app-backstage`, the chart's pod label).

`examples/complete/main.tf`: `backstage_enabled = var.backstage_enabled`
(default `true`) next to the Coder flags (k3d only; prod and DR keep the
module default `false` until §5 step 4).
Accepted cost: every k3d `just provision` creates the Backstage Ingress, so
the tailnet gets one more device (`backstage-sandbox`), even when Backstage
is not being tested.

Backstage lives in the shared namespace `platform-apps` (ADR-019). Terraform
owns it in `terraform/namespaces.tf`, always on, so `backstage.tf` has no
namespace resource; the ConfigMap, Ingress and OIDC Secret use
`kubernetes_namespace_v1.platform_apps.metadata[0].name`. Both Argo entries set
`createNamespace: "false"`. `values.yaml` sets `serviceAccount: {create: true,
name: backstage, automountServiceAccountToken: false}`.

### 4.4 Terraform: Pocket ID Layer 3 (`terraform/pocketid-oidc.tf`)

`pocketid_group.backstage_users` (`backstage-users`),
`pocketid_client.backstage` (`client_id = "backstage"`, confidential,
`pkce_enabled = true`, callback
`${local.backstage_url}/api/auth/oidc/handler/frame`, allowed group
`backstage-users`) and `kubernetes_secret_v1.backstage_oidc`
(`client_id` / `client_secret`, ADR-005 exception like `coder-oidc`), all
`count = var.pocketid_oidc_enabled && var.backstage_enabled ? 1 : 0`. No
output for the client id or secret: the cluster Secret is the only consumer.
A local backend start confirmed the module sends S256 PKCE and that exact
callback path (§8).

### 4.5 CNPG role (`argocd/platform/cnpg-cluster/values.yaml`, enable commit)

```yaml
    - name: backstage
      ensure: present
      login: true
      createdb: true        # ADR-018: Backstage creates backstage_plugin_* itself
      inherit: true
      connectionLimit: 40   # pool 3 x 3 plugin DBs = 9; hard cap on the shared cluster
      passwordSecret:
        name: postgresql-backstage-role
```

No `Database` CR (ADR-018 Decision §4). The comment above `roles:` gains
"backstage has none (CREATEDB, ADR-018)". Note: the ApplicationSet ignores
`.spec.managed.roles[].connectionLimit` in diffs, so Argo will not flag later
drift of the limit; check 1 (§6) reads it from Postgres.

### 4.6 SopsSecrets

Both are encrypted with the repo's `.sops.yaml` rule for
`argocd/.+\.enc\.yaml$` (age recipient `age1szps…k05rd`,
`encrypted_regex: ^(data|stringData)$`). No plaintext is ever written to
disk: `POSTGRES_PASSWORD` (`openssl rand -base64 32`) and
`AUTH_SESSION_SECRET` were piped straight into `sops encrypt` for the PR
file. The role file is **not in PR #47**: the enable commit creates it from
the coder role skeleton (`argocd/coder/sopssecret-postgresql-coder-role.enc.yaml`
shape, `password` empty), encrypts it, and then fills `password` from
`backstage-env` with the `sops set` copy command below, so both hold the
same password.

- `argocd/apps/backstage/secrets/sopssecret-backstage.enc.yaml` (PR #47,
  namespace `platform-apps`): Secret `backstage-env` with
  `POSTGRES_PASSWORD` and `AUTH_SESSION_SECRET`. **No `GITHUB_TOKEN`**
  (`check-backstage.sh` rejects the key).
- `GITHUB_TOKEN` comes from `kubernetes_secret_v1.backstage_github` in
  `terraform/backstage.tf`: Secret `backstage-github` in `platform-apps`,
  `count = var.backstage_enabled ? 1 : 0`, value `var.argocd_github_token`
  (the Argo CD repo token, already in the SOPS tfvars; ADR-018 §5), with a
  precondition that the token is not empty. ADR-005 seed exception like
  `coder-github-external-auth` (ADR-018 §6). Rotation: change
  `argocd_github_token` in the tfvars, `terraform apply` (updates the Argo CD
  repo Secret and `backstage-github`), then restart Backstage.

- `argocd/backstage/sopssecret-postgresql-backstage-role.enc.yaml` (enable
  commit only, created as above; namespace `postgresql`, same shape as the
  coder role:
  `kubernetes.io/basic-auth`, label `cnpg.io/reload: "true"`, `username:
  backstage`, `password`).

The DB password lives in two SopsSecrets because they are in two namespaces
(Coder does the same). When creating the role file, and after a rotation,
copy it from one file to the other without a decrypted file in the working
tree (needs sops ≥ 3.10):

```bash
sops -d --extract '["spec"]["secretTemplates"][0]["stringData"]["POSTGRES_PASSWORD"]' \
    argocd/apps/backstage/secrets/sopssecret-backstage.enc.yaml \
  | jq -R . \
  | sops set --value-stdin argocd/backstage/sopssecret-postgresql-backstage-role.enc.yaml \
      '["spec"]["secretTemplates"][0]["stringData"]["password"]'
```

A mismatch shows up as `password authentication failed` in the pod log.
`scripts/check-backstage.sh` compares the two values when both files exist
and sops can decrypt (age key present); CI without a key skips the compare.

### 4.7 Helm values (`argocd/apps/backstage/values.yaml`)

`fullnameOverride: backstage` (Service `backstage:7007` = TF Ingress
backend); `replicas: 1`; `strategy: Recreate` (one pod at a time, since
plugin migrations run on start-up); image `ghcr.io/vymarkov/backstage`, tag
`sha-de44643` (enable commit; was placeholder `sha-XXXXXXX` on PR #47), `pullPolicy:
IfNotPresent` (k3d local import); `args` re-list both image config files
(the chart replaces the CMD and appends its
`app-config-from-configmap.yaml`); `extraEnvVarsCM: [backstage-public]`;
`extraEnvVarsSecrets: [backstage-env, backstage-github]`; `AUTH_OIDC_CLIENT_ID` / `_SECRET`
from `Secret/backstage-oidc` (not optional: the pod waits for Layer 3);
requests 100m / 512Mi, limits 1 CPU / 1Gi (estimate); startup probe on
`/.backstage/health/v1/liveness`, 30 × 10 s; `appConfig.catalog.locations`
= the repo's `catalog-info.yaml` on `master` (rules `Component`, `User`);
chart ingress and bundled PostgreSQL off. To render values locally use
`just backstage-helm-template` (do not `helm template backstage --repo …`
from the repo root: the app directory shadows the chart name).

No Reloader: ADR-015 stays scoped to `homepage`. Every Secret and the
ConfigMap exist before the first sync (§5), so nothing appears late. After
rotating a secret (including `argocd_github_token` + `terraform apply`):
`kubectl -n platform-apps rollout restart deploy/backstage`.

### 4.8 `catalog-info.yaml` (repo root)

`Component` `k8s-homelab` (owner `user:default/vymarkov`) with the links
**Open in Coder**
(`https://coder.<tailnet>.ts.net/templates/kubernetes/workspace?param.git_repo=…&mode=auto`)
and **Open in Codespaces** (`https://codespaces.new/vymarkov/k8s-homelab`),
plus `User` `vymarkov` with `profile.email: owner@example.com` (must
equal the Pocket ID user email). The Coder link uses the prod host on every
cluster (ADR-018 Consequences).

### 4.9 `argocd/config/features.yaml`

PR #47: `app-backstage-secrets` (directory, wave 5) and `app-backstage`
(helm, chart `backstage` `2.10.2` from `https://backstage.github.io/charts`,
wave 10), both `enabled: "false"` / `autoSync: "false"`, namespace
`platform-apps`, `createNamespace: "false"`. Enable commit: add `app-backstage-db-role`
(directory `argocd/backstage`, namespace `postgresql`, wave 4) and set all
three to `"true"`.

## 5. Rollout

0. **Prerequisite for prod:** GitHub Actions runs jobs on the account again.
1. **k3d test** (§6) on a throwaway branch = PR branch + the enable commit
   with the locally built tag.
2. **Merge** PR #47 only with the owner's explicit approval in chat. Every entry
   is still `enabled: "false"`; there is no CNPG role; the tag is the
   placeholder; the app SopsSecret has no `GITHUB_TOKEN`.
3. The master push builds and pushes `sha-<merge commit>`.
4. **Prod:** the owner sets `backstage_enabled = true` in
   `terraform/terraform.enc.tfvars`, runs `terraform plan -out`, reviews it
   (expected: the Backstage resources listed in §6 pre-step 4, nothing else;
   `argocd_github_token` must already be set, the precondition fails
   otherwise) and applies `terraform/` (ConfigMap,
   `Secret/backstage-github`, Ingress, Pocket ID group + client + Secret;
   `platform-apps` already exists from ADR-019). This
   comes before step 6 (ADR-015 "Terraform apply before merge").
5. Add the owner to `backstage-users` in Pocket ID and mark his email
   **verified** (admin UI, user edit; DTO field `emailVerified`).
6. **Enable PR** (§3 E1–E4): role + role SopsSecret + `app-backstage-db-role`
   + all three entries on + the master tag from step 3. Never a direct push
   to `master`. **Until GitHub Actions runs jobs again, run
   `just backstage-check` (`./scripts/check-backstage.sh`) locally on the PR
   head before merging**; it must print `ok`, and its output goes into the
   PR. After that, the PR's `check-homepage` run is the gate. Merge only with
   The owner's explicit approval. On sync, CNPG may
   log one missing-Secret reconcile for the role until
   `app-backstage-db-role` syncs (seconds); its reconcile loop retries.

## 6. Verification (k3d, the owner's machine only)

Where: Cursor private worker `homelab-sandbox-101` (environment
`homelab-sandbox-101`, from DEVPOD env; do not pin `ENV`). k3d cluster
`homelab-sandbox` only. Never prod or DR.

Pocket ID sign-in on k3d is **open (owner decides)**; both options stand:

- **A. Sign-in on k3d:** run pre-step 7 and checks 6–8 on k3d. OIDC
  (hairpin DNS to `pocket-id-sandbox`, `email_verified`, the email
  resolver) is the riskiest part, so it is proved before merge.
- **B. Defer sign-in to prod:** with the owner's explicit OK, skip pre-step 7
  and checks 6–8 on k3d; they run for the first time on prod after §5
  step 6.

The test runs from a throwaway branch (e.g. `archy/adr-018-k3d`) built on
the PR head, never on the PR branch itself. It carries test-only edits
(CNPG role, role SopsSecret, `features.yaml` entries, image tag, catalog
location, and `targetRevision` in `argocd/root-app.yaml` and
`argocd/bootstrap/applicationset.yaml`) because Argo CD reads Git, not
the working tree. The image is built locally and imported into k3d
(`just backstage-image <tag>`, `just backstage-k3d-import <tag>`); no
registry pull. The throwaway branch is never merged.

The catalog `url` location must use a slash-free ref (full commit SHA)
when the test branch name contains `/`. Backstage (`git-url-parse`)
splits `archy/adr-018-k3d` into ref `archy` and a nested path; GitHub
returns 404, the User entity is not ingested, and sign-in fails with
"unable to resolve user identity".

Tests never run destroy (`just destroy` / `just k3d-down`, or deleting
the cluster / tailnet devices). Tailscale HTTPS certificates come from a
third-party service that rate-limits per day. Provision runs are kept
minimal: one `just provision`, then Argo CD rolls updates by image tag /
location changes plus `kubectl -n platform-apps rollout restart
deploy/backstage`.

Pre-steps:

1. **First: `just backstage-image <tag>`** on a clean checkout of the PR
   head. The multi-stage Docker build has never run (not in CI, not on
   the box: backend bundle, `yarn workspaces focus --production` with the
   3-day npm age gate), so it is the first thing proved. Record the
   result (pass, or the failing step) in PR #47. Tag `sha-<PR head 7>`;
   build before pre-step 6, which moves `HEAD`. No cluster needed.
2. The k3d sandbox must first be recreated with `--snapshotter=native`
   (pending decision and separate PR).
3. No token step: `examples/complete` already passes `argocd_github_token`
   (`local.secrets.argocd.github_token`), and Terraform copies it into
   `Secret/backstage-github` (§4.6).
4. `just k3d-up` → `eval "$(just k3d-env)"` → `just provision` (once;
   later updates are image tag / location + rollout restart, not another
   provision). `examples/complete` applies `backstage_enabled = true`;
   the recipe's staged applies (Argo first, then root app, then Pocket ID
   Layer 3 once `platform-pocket-id` is Healthy) create `platform-apps`
   (always), the ConfigMap, `Secret/backstage-github` and Ingress early
   and `backstage-users` / client / `Secret/backstage-oidc` in the last
   apply. Expected `terraform` resources:
   `module.k8s.kubernetes_namespace_v1.platform_apps` (no count),
   `…kubernetes_config_map_v1.backstage_public[0]`,
   `…kubernetes_secret_v1.backstage_github[0]`,
   `…kubernetes_ingress_v1.backstage_tailscale[0]`,
   `…pocketid_group.backstage_users[0]`, `…pocketid_client.backstage[0]`,
   `…kubernetes_secret_v1.backstage_oidc[0]`.
5. `just backstage-k3d-import <tag>` loads that image into
   `homelab-sandbox` (pass the tag from pre-step 1). The default
   `IfNotPresent` pull policy for a non-`latest` tag means no GHCR pull.
   Rerun it whenever the cluster is recreated.
6. Until ADR-016 (`gitops_revision`) exists, create the throwaway branch
   on the PR head (never on the PR branch). Push the test-only edits so
   Argo can read them. Point the catalog location at a slash-free SHA
   (see above). Do not merge the branch.
7. Sandbox Pocket ID (`pocket-id-sandbox`, option A only): user A in
   `backstage-users`; user B not in the group. Backstage only takes
   `email` from userinfo when `email_verified` is true. Pocket ID
   `EMAILS_VERIFIED` only affects new or changed emails and needs
   `UI_CONFIG_DISABLED=true`, so mark user A's email verified once in
   the Pocket ID UI. User A's email must equal the `User` entity's
   `spec.profile.email` in `catalog-info.yaml`.

Checks (each must pass):

| # | Check | Command / action | Expected |
| --- | --- | --- | --- |
| 1 | Role exists with CREATEDB and limit | `kubectl -n postgresql exec postgresql-1 -- psql -U postgres -tc "select rolcreatedb, rolconnlimit from pg_roles where rolname='backstage'"` | `true\|40` |
| 2 | Apps healthy | `kubectl -n argocd get applications app-backstage app-backstage-secrets app-backstage-db-role platform-cnpg-cluster-helm` | `Synced` / `Healthy` |
| 3 | Pod ready | `kubectl -n platform-apps get pods -l app.kubernetes.io/instance=app-backstage` | `1/1 Running`, 0 restarts after startup |
| 4 | Plugin databases created | `kubectl -n postgresql exec postgresql-1 -- psql -U postgres -tc "select datname from pg_database where datname like 'backstage_plugin_%'"` | `backstage_plugin_app`, `_auth`, `_catalog` |
| 5 | Pods reach Pocket ID | `kubectl -n platform-apps run t --rm -it --image=curlimages/curl --restart=Never -- curl -sS -o /dev/null -w '%{http_code}' https://pocket-id-sandbox.<tailnet>.ts.net/.well-known/openid-configuration` | `200` |
| 6 | Member signs in | browser → `https://backstage-sandbox.<tailnet>.ts.net` → "Sign in using Pocket ID" as user A | signed in as `user:default/vymarkov` |
| 7 | Non-member refused | same as user B | Pocket ID "You are not allowed to access this service"; no Backstage session |
| 8 | No guest | sign-in page; `curl -s -o /dev/null -w '%{http_code}' -X POST https://backstage-sandbox.<tailnet>.ts.net/api/auth/guest/refresh` | only the Pocket ID option; `404` |
| 9 | Catalog | Catalog page | `k8s-homelab` Component, owner `vymarkov` |
| 10 | Links | open both links on the entity page | Coder create page for template `kubernetes` with `git_repo` filled (prod host on every cluster; ADR-018 "Why the Coder link is not per-environment"); `codespaces.new` page for the repo |
| 11 | Homepage tile | Homepage `Platform` group | `Backstage` tile, link works, pod status shown |
| 12 | Offline guards | `just backstage-check` on the throwaway branch | `ok` |

Checks 6–8 apply under option A only. Rerun 2, 3, 6–11 on prod after §5
step 6.

## 7. Out of scope

- Stage 2 plugins (GitHub Actions, Coder plugin, Codespaces plugin, GitHub
  discovery): ADR-018 Future.
- CNPG backups. `backups.enabled` is `false` for the whole cluster today.
  Backups are cluster-wide, so once enabled they cover the
  `backstage_plugin_*` databases with no extra work. Until then Backstage
  data is rebuilt from Git (catalog) plus sign-in.
- TechDocs, Scaffolder, search, notifications, permission policies: removed
  from the image (§4.1); stage 2 at the earliest.
- Teardown. If Backstage is removed: disable the entries, remove the role
  from `cnpg-cluster/values.yaml` (or set `ensure: absent`), set
  `backstage_enabled = false`, then drop the `backstage_plugin_*` databases
  by hand.

## 8. Verification status

Checked on the box (Node 24.22.1, no cluster, no Docker build):

- `yarn install --immutable`, `yarn tsc`, `yarn --cwd packages/backend
  build`, `yarn test` (1 suite) and `yarn lint:all` pass after every removal
  in §4.1 (including frontend `plugin-auth` and `permission-backend`).
- Local backend start (dev config, in-memory SQLite, a public OIDC metadata
  URL): readiness `ok`; `/api/auth/oidc/start` redirects with
  `code_challenge_method=S256` and `redirect_uri=…/api/auth/oidc/handler/frame`;
  `/api/auth/guest/refresh` is `404`; the catalog API requires a token.
- `terraform fmt -check`, `init -backend=false` + `validate` for
  `terraform/`, `examples/complete/`, `examples/disaster-recovery/`; `helm template` of
  chart 2.10.2 with the values; CNPG cluster chart 0.8.1 renders the role;
  ApplicationSet render of `app-backstage`; all `scripts/check-*.sh`.

Still open (k3d, §6):

1. CNPG `pg_hba` accepts non-TLS password logins from pods (Coder's
   connection string is encrypted, so its `sslmode` is unknown). If not, add
   `ssl: { rejectUnauthorized: false }` or the CNPG CA.
2. k3d `ts.net` DNS: the forward is TF-owned only on Talos
    (external CoreDNS config). Check 5 shows whether k3d needs its own
   CoreDNS forward.
3. The live Coder template is named `kubernetes` (pushed by CLI;
   `coderd_template` is commented out in `terraform/coder-workspaces.tf`).
4. Coder's legacy `/templates/<name>/workspace` route still works (no org
   in the path).
5. The multi-stage `docker build` (§4.1.6) on the worker (§6 pre-step 1).
6. Pocket ID sign-in on k3d (§6 option A) or deferred to prod (option B):
   The owner decides.
7. GitHub Actions on the account runs jobs again (prod prerequisite, §5
   step 0). Until then the enable PR is gated by a local
   `just backstage-check` (§5 step 6).
