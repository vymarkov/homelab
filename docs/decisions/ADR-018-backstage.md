# ADR-018: Backstage developer portal on the homelab cluster (stage 1)

## Status

Proposed

## Date

2026-10-21

## Context

The owner wants to try **[Backstage](https://backstage.io)** (Spotify's developer
portal, CNCF) in the homelab. He also wants to know how it fits with the
**Coder** platform that is already running (ADR-007/008/009/011), with GitHub,
and with GitHub Codespaces. The request said "HomeLab Stage", but the repo has
no stage environment. `var.env` only takes `prod` or `sandbox`, and it changes
nothing except the MagicDNS suffix (`local.ts_suffix`). Every cluster's Argo
reads the same `argocd/config/features.yaml` at `HEAD`. So "stage" here means
**the normal homelab cluster** (`terraform/`, `env = prod`). It is tested first
on the k3d sandbox (`examples/complete/`, `env = sandbox`).

GitOps / secrets / IdP order: **ADR-002** / **ADR-003** / **ADR-005** /
**ADR-006**. URL, OIDC and Tailscale Ingress pattern: **ADR-007**
(`terraform/coder.tf`, `terraform/pocketid-oidc.tf`).

### Backstage facts (checked 2026-10-21)

- Release **v1.56.1** (2026-10-21). `@backstage/create-app` **0.9.3**
  (published 2026-10-20) scaffolds Backstage **1.56.0** (`backstage.json`) on
  the **new frontend system** and the **new backend system**.
- Official Helm chart `backstage` **2.10.2** (2026-09-22), repo
  `https://backstage.github.io/charts` (also
  `oci://ghcr.io/backstage/charts/backstage`). License Apache-2.0.
- The chart's default image `ghcr.io/backstage/backstage:latest` is a demo
  build. The chart README says it is "not suitable for production" and that
  any plugin needs **your own app image**. Plugins are npm packages compiled
  into the app. Upstream dynamic plugins
  (`@backstage/backend-dynamic-feature-service`) are backend-only and
  experimental.
- **PostgreSQL** is required outside development (SQLite is in-memory, dev
  only). By default Backstage gives **every plugin its own database**
  (`backstage_plugin_<id>`) and creates them itself: it connects to the
  `postgres` database and runs `CREATE DATABASE`. The role therefore needs
  `CREATEDB`. The alternative is `pluginDivisionMode: schema` (one database,
  one schema per plugin).
- **Generic OIDC** sign-in: `@backstage/plugin-auth-backend-module-oidc-provider`
  plus a custom sign-in page / API ref in the frontend (a code change, so it
  has to be in the image). Callback is
  `{backend.baseUrl}/api/auth/oidc/handler/frame`. The default profile
  transform sets `profile.email` **only when the IdP sends
  `email_verified: true`**. The guest provider is meant for development only.
- No license or edition gate: Backstage, the chart and every module used here
  are Apache-2.0 open source. "Open in Coder" links use the template
  create page, which Coder CE has. Codespaces billing is the GitHub account's
  own (free monthly quota for personal accounts).

### Integrations (checked 2026-10-21)

| Integration | Exists | Package / mechanism | Maintainer, last release | Needs | Stage 1? |
| --- | --- | --- | --- | --- | --- |
| GitHub catalog (one repo) | yes | `integrations.github` + static `catalog.locations` URL | Backstage core | token with Contents: read | **yes** |
| GitHub discovery (many repos) | yes | `@backstage/plugin-catalog-backend-module-github` 0.14.1 | Backstage, 2026-10-20 | PAT or GitHub App; org ingestion needs an org (vymarkov is a user) | no |
| GitHub Actions view | yes | `@backstage-community/plugin-github-actions` 1.5.1 | community, 2026-10-12 | GitHub auth provider (OAuth App) | no |
| Coder plugin | yes, **alpha** | `@coder/backstage-plugin-coder` 0.5.0-alpha.0 | Coder, 2025-10-31; repo idle since | Coder OAuth2 provider (`CODER_OAUTH2_PROVIDER_ENABLE=true`), proxy; open issue #142 (same-cluster HTML responses); "Open in Coder" and Scaffolder are still on its roadmap | no |
| Open in Coder | yes | plain link to `/templates/<tpl>/workspace?param.<p>=…&mode=auto` (Coder shows a consent dialog) | Coder docs | nothing in Backstage | **yes** |
| Codespaces plugin | community only | `@adityasinghal26/plugin-github-codespaces` 1.0.4 | single maintainer, 2024-03-16 | GitHub OAuth with `codespace` scope | no |
| Open in Codespaces | yes | link `https://codespaces.new/<owner>/<repo>` (repo has `.devcontainer/`) | GitHub | nothing in Backstage | **yes** |

This ADR decides stage 1: delivery, image, auth, database, catalog contents,
exposure, and test path. Stage 2 plugins are listed under Consequences.

## Decision

1. **Argo owns the Backstage Helm release**: chart `backstage` **2.10.2**
   from `https://backstage.github.io/charts`, entry `app-backstage` in
   `features.yaml`, `sourceKind: helm`, shared namespace **`platform-apps`**
   (ADR-019, `createNamespace: "false"`), own ServiceAccount `backstage`
   without a token, wave
   **10**, **one replica**. No Terraform `helm_release`, no
   `kubernetes_manifest`.
2. **Own minimal image**, source in **`backstage/`** in this repo (scaffolded
   with `@backstage/create-app` 0.9.3), cut down to **catalog + OIDC sign-in
   + app shell**:
   1. add `@backstage/plugin-auth-backend-module-oidc-provider` to the backend
      and a frontend module with the OIDC API ref and sign-in page
      ("Sign in using Pocket ID");
   2. **what remains** — backend: `app-backend`, `auth-backend` + the OIDC
      module, `catalog-backend` + `catalog-backend-module-logs` (logs
      catalog-info.yaml errors). Frontend: `frontend-defaults`, `catalog`
      (at `/`), `org` (User page), `user-settings` (settings page and
      **sign-out**), the nav module;
   3. **removed** from the scaffold: guest auth provider (guest sign-in is
      **off**) and the unused GitHub auth provider dependency; **MCP actions**;
      **scaffolder** with its **GitHub module**, notifications module and the
      catalog Template model; **proxy-backend**; **permission-backend with the
      allow-all policy**; search (+ pg engine and collators); TechDocs;
      Kubernetes (superseded by ADR-021); notifications; signals; user-settings-backend; frontend
      home, api-docs, catalog-graph, catalog-import, app-visualizer, auth
      (consent page for the MCP client flow); the guest-based Playwright e2e
      test, the scaffold's own `catalog-info.yaml` and `examples/template/`.
      `better-sqlite3` moves to devDependencies (dev config only);
   4. **no permission policy**: `permission.enabled: false`. Backstage then
      allows every action to every signed-in user, which is exactly what the
      removed allow-all policy did. That is accepted while `backstage-users`
      is one person (see Risks);
   5. `app-config.yaml` (dev) replaces `auth.providers.guest` with the same
      OIDC provider (env-driven) and drops the blocks of removed plugins;
      `app-config.production.yaml` reads every host, URL and secret from env.
   6. **Multi-stage `backstage/Dockerfile`** (Backstage docs), replacing the
      scaffold's host-build `packages/backend/Dockerfile`: the image builds
      with Docker alone, so CI and a local build for k3d run the same steps.
   If a removal breaks `yarn tsc`, the build or start-up, that one package is
   put back and named here and in Consequences before merge.
   GitHub Actions (`.github/workflows/backstage-image.yml`, modelled on
   ADR-011's `devcontainer-prebuild.yml` but one amd64 job, since the nodes
   are x86) runs on **`pull_request`**, **push to `master`**, and
   **`workflow_dispatch`**. Path filters apply to PR and master push
   (`backstage/**` and the workflow file); dispatch has none. **PR runs only
   build** (job `build`: type-check, bundle, image) and never push, so
   unreviewed code and Dependabot PRs never reach the public package through
   the `pull_request` event. **Primary publish path is `workflow_dispatch`**
   (owner, 2026-10-27: «Не прибирай workflow dispatch і залиш як основний
   варіант для збору docker image для backstage»): job `publish` on the
   selected ref pushes **`ghcr.io/vymarkov/backstage:sha-<7>`** (first seven
   of that commit) with `GITHUB_TOKEN`; `packages: write` is granted to
   `publish` only, the workflow default is `contents: read`. **Push to
   `master` still runs the same `publish` job.** GHCR tags are mutable; our
   workflow never reuses a `sha-*` tag, so treating them as immutable is a
   convention, not a registry guarantee. Values pin one real `sha-*` tag
   (and, for ADR-021, a digest) before the app is enabled (never `latest`).
   The package is **public** (decided by the owner, 2026-10-21; the image holds
   no secrets), so no pull secret is needed. **Consequence of dispatch as
   primary:** anyone with write access to a branch can dispatch this
   workflow on that ref and push a public `sha-<7>` tag. Restricting that
   (trusted refs only, environment protection) is an **accepted open risk**
   (owner, 2026-10-28: «приймаю цей ризик»; recorded on ADR-022). Dispatch
   stays the primary publish path. The k3d test can still build locally and
   `k3d image import` (Decision 8).
3. **UI login = Pocket ID OIDC only.** Terraform Layer 3
   (`terraform/pocketid-oidc.tf`) creates group **`backstage-users`** and
   client **`backstage`** (callback
   `{BACKSTAGE_URL}/api/auth/oidc/handler/frame`). It also seeds
   `Secret/backstage-oidc` (`client_id` / `client_secret`) as a
   `kubernetes_secret_v1`. This is the documented ADR-005 / ADR-007 exception
   for OIDC client secrets. Sign-in resolver
   **`emailMatchingUserEntityProfileEmail`**: only users with a `User` entity
   in the catalog whose email matches can sign in. Pocket ID refuses
   non-members of `backstage-users` before that. Backstage pods are expected
   to reach Pocket ID the same way Coder pods do: through the Tailscale
   Ingress hairpin plus the `ts.net` DNS forward (`docs/coder-platform.md`);
   on k3d this is still an open question (below).
4. **Postgres = shared CNPG cluster `postgresql`**, managed role
   **`backstage` with `createdb: true`** (owner's choice) and
   **`connectionLimit: 40`** (enforces the pool budget on the shared cluster,
   `max_connections` 100), password from a `SopsSecret`. Backstage creates
   its own `backstage_plugin_*` databases (3 with the image above: `app`,
   `auth`, `catalog`). The role and its SopsSecret land in the **same
   commit** that enables Backstage (Deploy order), so CNPG never carries a
   role whose Secret is not coming.
   **This deviates** from the one-`Database`-CR-per-app pattern
   (atuin / pocketid / coder). Why: Backstage creates one database per plugin
   by itself, and the plugin list changes with the image. One CR per plugin
   database would have to be kept in sync with the image by hand.
   **No `Database` CR** is created: Backstage never uses a database named
   `backstage`, and `connection.database` must stay unset. If it were set,
   every plugin would share that one database.
5. **Catalog = this repo only.** One static location, set in the Helm
   values (not baked into the image, so a test branch can point it at
   itself), reads `catalog-info.yaml` in the repo root. There is no
   discovery. That file holds the `Component` `k8s-homelab`, the `User`
   `vymarkov` (email **owner@example.com**, the same as in Pocket ID)
   and two `metadata.links`: **Open in Coder** (template `kubernetes`,
   parameter `git_repo`, as in `coder/templates/kubernetes/`; the live name
   and route are open questions below) and **Open in Codespaces**. The repo is private, so
   `integrations.github` needs a **read-only** token: repository
   `vymarkov/k8s-homelab`, **Contents: read** (plus the mandatory
   Metadata: read). **Backstage reuses the Argo CD repo token**
   `argocd_github_token` (owner, 2026-10-25). It already does exactly this
   job (Argo CD clones this repo with it; `terraform/variables.tf` documents
   `contents:read`) and is already in the SOPS tfvars of every cluster: no new
   token, no new SOPS key, no rotation. Terraform copies it into
   `Secret/backstage-github` (key `GITHUB_TOKEN`) in `platform-apps`
   (ADR-019), gated by `backstage_enabled`, with a precondition that the
   token is not empty. The Cursor agents PAT
   (`cursor_self_hosted_agents_github_pat`) is **not** reused: it also covers
   the dotfiles repo, `read:packages` and agent `git push`. The real scope of
   the Argo CD token cannot be seen from the repo (it is encrypted, and
   `terraform/argocd.tf` also allows a classic `repo` token). If it is a
   classic token, replace it with a fine-grained one (this repo only,
   Contents: read) before prod; one tfvars change updates both Secrets. No GitHub App:
   GitHub Apps are built for organization repos, and the Coder GitHub App
   (ADR-009) has other permissions and stays separate.
6. **Secrets**: `SopsSecret` for the DB role password, the DB password copy
   in `platform-apps` (`backstage-env`) and `AUTH_SESSION_SECRET`. The
   password and session secret are random and were encrypted straight from a
   pipe. Two Secrets are Terraform-seeded: `backstage-oidc` (Decision §3) and
   `backstage-github` (Decision §5). `GITHUB_TOKEN` is **not** in the
   SopsSecret; `scripts/check-backstage.sh` fails if the key comes back, so
   the two `envFrom` sources never carry the same key.

   **ADR-005 exception (`backstage-github`).** ADR-005 and AGENTS.md require
   day-2 app secrets to be `SopsSecret` CRs. `backstage-github` is a
   documented seed exception of the same kind as
   `Secret/coder-github-external-auth` (ADR-009, `terraform/coder.tf`): the
   value is a platform credential Terraform already holds for Argo CD
   (`argocd_github_token`, offline SOPS tfvars, already in Terraform state),
   so a second copy in a Git `SopsSecret` would only add a second place to
   rotate. The exception covers this one Secret and key, always with the
   value of `argocd_github_token`. A Backstage token with any other value or
   scope goes back into a `SopsSecret`.
7. **Exposure**: the Terraform-owned shared namespace `platform-apps`
   (`terraform/namespaces.tf`, ADR-019; no Backstage namespace resource) and
   `kubernetes_ingress_v1` (class
   `tailscale`, `local.tailscale_ingress_annotations`), host
   **`backstage${ts_suffix}`**. A Terraform `backstage-public` ConfigMap
   carries `BACKSTAGE_BASE_URL` and the Pocket ID metadata URL, so Git
   values stay the same on every cluster (Coder `coder-public` pattern).
   The chart ingress stays disabled. Everything is gated by
   `var.backstage_enabled` (default `false`). The Ingress carries the
   Homepage tile (ADR-013, merged in #42):
   `merge(local.tailscale_ingress_annotations, local.homepage_annotations["backstage"])`
   with a `backstage` entry in `locals.tf` (group `Platform`), like `coder`
   and `argocd`. **No Reloader** (ADR-015 stays scoped to `homepage`): every
   Secret and the ConfigMap exist before the first sync (Deploy order), so
   nothing appears late; after a secret rotation (including a new
   `argocd_github_token` and `terraform apply`) run
   `kubectl -n platform-apps rollout restart deploy/backstage`.
8. **Test on k3d only, on the owner's own machine** (worker
   `homelab-cursor-agent-prod-0`), never on a cloud machine. This needs the
   pending k3d sandbox rebuild with `--snapshotter=native`. **The first k3d
   step is `just backstage-image`**: the Docker build has never run (not in
   CI, not on the box), so it is the first thing to prove; record its result
   in PR #47. The image is then loaded into `homelab-sandbox`
   (`just backstage-k3d-import`), because PR runs do not push. Prod sees
   nothing until the PR merges, `backstage_enabled = true` is applied, and
   then the enable commit lands.

### Deploy order

```mermaid
flowchart TB
  pr["PR #47 merged: entries present, enabled false; no CNPG role; tag placeholder"] --> img
  pr --> tf
  img["CI: workflow_dispatch (primary) or master push: ghcr.io/vymarkov/backstage:sha-*"] --> en
  tf["terraform apply, backstage_enabled = true: backstage-public + Secret backstage-github + Ingress in platform-apps"] --> l3["TF Layer 3: backstage-users + client backstage + Secret backstage-oidc"]
  idp["Pocket ID Healthy"] --> l3
  l3 --> en["Enable PR, local check-backstage ok: CNPG role backstage + role SopsSecret + all three entries enabled + master image tag"]
  en --> app["wave 0 role, 4 role Secret, 5 app secrets, 10 app-backstage"]
```

Waves are a convention (ADR-006). Hard rules: every entry stays
`enabled: "false"` until `terraform apply` has created `Secret/backstage-github`
and `Secret/backstage-oidc` (the namespace `platform-apps` always exists) (the ADR-015 "Terraform apply before merge" rule),
and the CNPG role is only added by the enable commit, together with its
SopsSecret. Inside that one sync, CNPG may log a missing Secret for one
reconcile until `app-backstage-db-role` syncs (seconds); CNPG's reconcile
loop retries on its own. (The `cnpg.io/reload` label on the Secret only
makes CNPG pick up later password changes.)
`argocd/apps/backstage/values.yaml` uses the master-published tag
`sha-de44643` (CI `publish` for merge `de44643`). The placeholder
`sha-XXXXXXX` is gone. `scripts/check-backstage.sh` (CI, `homepage-checks.yaml`)
fails when `app-backstage` is enabled without a real `sha-*` tag, without
the CNPG role, or with the role and its SopsSecret apart. It always fails
when `GITHUB_TOKEN` is in the app SopsSecret or `backstage-github` is
missing from `extraEnvVarsSecrets`.

**The enable commit lands via a PR**, never as a direct push to `master`,
and merges only with the owner's approval. The guard can only block that PR
from Actions, and GitHub Actions does not run jobs on this account today.
**Until Actions runs again, run `just backstage-check`
(`./scripts/check-backstage.sh`) locally on the enable PR head before
merging it**; it must print `ok`, and the output goes into the PR. Once
Actions runs, `check-homepage` (which runs the guard) gates the PR; making
it a required check in branch protection is the owner's call.

## Alternatives Considered

### Demo image + guest login

No setup, but the demo image has no OIDC and no way to add plugins, and guest
sign-in is development-only (`dangerouslyAllowOutsideDevelopment` to force
it). Anyone on the tailnet would be "guest". **Rejected** (it fails the
AGENTS.md OIDC rule).

### Demo image behind oauth2-proxy

It would protect the UI with Pocket ID without building an image. But
Backstage would still see every user as guest (no identity, no ownership).
It would also add a second component to run, and we would need our own image
anyway for any stage 2 plugin. **Rejected.**

### Red Hat Developer Hub (RHDH) with dynamic plugins

RHDH is supported Backstage (1.10 GA 2026-06-10). Plugins come from
`dynamic-plugins.yaml` without rebuilding an image. But it is heavier, its
chart is OpenShift-first (the community chart wraps the upstream chart), its
community image tags float (`next`), and there is no Coder dynamic plugin.
**Rejected for stage 1**; revisit if rebuilding the image becomes the main
cost.

### `pluginDivisionMode: schema` with one `Database` CR

This would fit the existing pattern exactly (one CR, a role without
`CREATEDB`). **Not chosen**: the owner prefers the upstream default (one
database per plugin). Switching later means a fresh start or a data move.
Stage 1 holds no data that cannot be rebuilt from Git.

### Roadie or Port (SaaS)

Hosted portals. They cannot reach tailnet-only Coder / Pocket ID without
their agents, they cost money, and they move data outside the lab.
**Rejected.**

### Own fine-grained PAT in the app SopsSecret

The first draft: a Backstage-only fine-grained PAT, encrypted in
`backstage-env`. Least privilege per app, but one more personal token to
create, store and rotate, for the same read access Argo CD already has.
**Rejected** by the owner (2026-10-25): reuse `argocd_github_token` through
Terraform (Decision §5).

### GitHub App instead of a PAT

Higher rate limits and no personal token. But the docs say GitHub Apps are
for organization repositories; vymarkov is a personal account, and one repo
read every few minutes is far below the PAT limit. **Rejected for stage 1.**

## Consequences

**Positive:** Same GitOps path as Coder and Atuin; one IdP; no plaintext
secrets in Git; a small image we control; Coder and Codespaces entry points
without alpha plugins; nothing new on the cluster except one app, one role
and one Ingress.

**Risks:**

- We now maintain a Node/Yarn app (`backstage/`). Backstage ships monthly,
  sometimes with breaking changes. Upgrades are manual
  (`backstage-cli versions:bump`).
- `CREATEDB` lets the `backstage` role create any number of databases on the
  shared cluster. CNPG does not manage these databases. Removing Backstage
  means dropping them by hand.
- Sign-in fails if Pocket ID does not send `email_verified: true` for the
  user (`EMAILS_VERIFIED` defaults to `false`). The admin must mark the email
  verified on the user.
- The catalog file is static Git, so its Coder link is the prod host on every
  cluster (see **Why the Coder link is not per-environment**).
- The token is shared with Argo CD. Its expiry or revocation breaks both
  Argo CD repo access and the Backstage catalog refresh (the UI keeps the
  last good data). After a rotation, `terraform apply` updates both Secrets;
  Backstage then needs a rollout restart (no Reloader).
- `GITHUB_TOKEN` sits in Terraform state (already true for the Argo CD copy)
  and any pod in `platform-apps` could mount `backstage-github` (ADR-019:
  review is the only wall).
- No permission policy: every signed-in user can do every action (refresh
  or unregister entities, register new catalog locations through the API).
  Impact is small (read-only repo token, location rules allow only
  `Component`/`User`, Pocket ID group gate). Fine while `backstage-users` is
  only the owner; a real policy is needed before adding anyone.
- `connectionLimit: 40` caps the role. If a stage 2 plugin pushes the pool
  above it, Backstage logs connection errors; raise the limit in the same
  change. Optional hardening, not adopted: turn `createdb` off after the
  first healthy start and on again only for upgrades that add plugins.
- **`workflow_dispatch` is the primary image publish path** (owner,
  2026-10-27 quote in Decision §2). `publish` also runs on push to
  `master`. The package is public: any branch a writer can dispatch can
  push `sha-<7>` to GHCR. Restricting dispatch (trusted refs only,
  environment protection) is an **accepted open risk** (owner, 2026-10-28:
  «приймаю цей ризик»).
- `app-config.yaml` (dev) now needs `AUTH_OIDC_*` and `AUTH_SESSION_SECRET`
  for `yarn start`: there is no guest login, also in development.
- **Backups:** CNPG backups are cluster-wide and off today
  (`backups.enabled: false`). Once they are enabled, the
  `backstage_plugin_*` databases are covered with no extra work. Until then
  Backstage data is rebuilt from Git plus sign-in.

### Why the Coder link is not per-environment

The catalog file is static Git content. It cannot read env vars; Backstage
descriptor substitutions only include files and URLs. One **Open in Coder**
link therefore serves every cluster. Coder workspaces are development
environments and live only on the prod Coder, so sandbox and DR Backstage
intentionally open prod Coder.

Alternatives considered and **rejected**:

- **Official `@coder/backstage-plugin-coder`.** It supports only the legacy
  frontend system (new-frontend migration PR #149 closed unmerged, issue
  #154 closed `not_planned`). It needs a backend proxy plus per-user Coder
  auth / an OAuth app per environment, and it has no Open-in-Coder button.
  This lab's Backstage 1.56 is new-frontend only.
- **Terraform-generated ConfigMap Component** carrying
  `local.coder_access_url`. It works, but it splits the entity between Git
  and Terraform.
- **A small custom new-frontend extension** that reads `coder.accessUrl`
  from config. Revisit this if more Coder-enabled components appear.

**Accepted limitation.** Revisit with the custom extension if
per-environment links become needed.

### Authentication / OIDC

| Item | Value |
| --- | --- |
| Group | `backstage-users` |
| Client id | `backstage` |
| Callback | `{BACKSTAGE_URL}/api/auth/oidc/handler/frame` where `BACKSTAGE_URL = https://backstage${ts_suffix}.<tailnet>.ts.net` |
| Issuer / metadata | `https://pocket-id${ts_suffix}.<tailnet>.ts.net/.well-known/openid-configuration` |
| Cluster Secret | `backstage-oidc` (`client_id` / `client_secret`) via TF |
| GitHub token | `backstage-github` (`GITHUB_TOKEN` = `argocd_github_token`) via TF |
| Resolver | `emailMatchingUserEntityProfileEmail` |
| Guest | off (module removed) |

### Future (stage 2, each needs its own ADR or amendment)

- **Argo CD community plugin**: [ADR-022](ADR-022-backstage-argocd-plugin.md)
  (Proposed; local instance, packaged in this repo).
- **GitHub Actions plugin**: needs the GitHub auth provider (a GitHub OAuth
  App) as an extra, non-sign-in provider.
- **Coder workspaces card**: [ADR-024](ADR-024-backstage-coder-workspaces-plugin.md)
  (local backend plugin + entity card; community `@coder/backstage-plugin-coder`
  rejected).
- **Codespaces plugin**: not before it is maintained again (last release
  2024-03).
- **GitHub discovery** for more repos (`catalog-backend-module-github`).

### Open questions (checked during implementation, spec §8)

- Restricting Backstage image `workflow_dispatch` (trusted refs only,
  GitHub environment protection, or similar): **accepted as an open risk**
  (owner, 2026-10-28: «приймаю цей ризик»). Dispatch stays the primary
  publish path (owner, 2026-10-27: «Не прибирай workflow dispatch і залиш
  як основний варіант для збору docker image для backstage»). ADR-022's
  plugin image pin used this path (`sha-a09e974`, run 40540026762).
- k3d pods resolve `*.ts.net`: the CoreDNS forward is TF-owned only on Talos.
- The live Coder template is named `kubernetes`, and the legacy
  `/templates/<name>/workspace` route (no org in the path) still works.
- CNPG `pg_hba` accepts non-TLS password logins from pods.
- The multi-stage `docker build` itself (not run yet; `yarn install
  --immutable`, `yarn tsc`, the backend build, the unit test and a local
  backend start were run on Node 24.22.1, spec §8).

## Implementation notes

Spec: `docs/superpowers/specs/2026-10-21-backstage-design.md`. The owner
decided (2026-10-21) to carry the implementation in the same PR #47, so it
holds this ADR, the spec and the code; the enable commit follows the merge
as its own PR.

| Phase | Work | Done when |
| --- | --- | --- |
| A | PR #47: `backstage/` app + multi-stage Dockerfile + CI workflow + just recipes | `yarn tsc` / backend build pass; PR CI build green once Actions runs |
| B | Same PR: TF `backstage.tf` (incl. `Secret/backstage-github` from `argocd_github_token`), variable, Layer 3 client, Homepage tile; app SopsSecret (no `GITHUB_TOKEN`); `features.yaml` entries `app-backstage-secrets` + `app-backstage`, `enabled: "false"`; `catalog-info.yaml`; `scripts/check-backstage.sh`. **No** CNPG role, role SopsSecret or `app-backstage-db-role` | `fmt`/`validate`/check scripts pass, nothing enabled |
| C | k3d on `homelab-cursor-agent-prod-0`: first `just backstage-image` (the Docker build's first run; result recorded in PR #47), then `just backstage-k3d-import`, `just provision`, Argo on a throwaway branch = PR branch + the enable commit with the local tag (spec §6) | Image builds; acceptance checks pass |
| D | Merge (owner's approval); GitHub Actions runs again; master push pushes the image; prod `terraform apply` with `backstage_enabled = true`; then the enable PR (role + role SopsSecret + entries on + master-built tag), merged after `just backstage-check` prints `ok` locally (while Actions is down) and the owner approves | Same checks on prod |
