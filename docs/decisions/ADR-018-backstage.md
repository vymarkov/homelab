# ADR-018: Backstage developer portal on the homelab cluster (stage 1)

## Status

Proposed

## Date

2026-10-21

## Context

Vitaly wants to try **[Backstage](https://backstage.io)** (Spotify's developer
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

- Release **v1.56.1** (2026-10-21); `@backstage/create-app` **0.9.3** scaffolds
  apps on the **new frontend system** and the **new backend system**.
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
   `features.yaml`, `sourceKind: helm`, namespace **`backstage`**, wave
   **10**, **one replica**. No Terraform `helm_release`, no
   `kubernetes_manifest`.
2. **Own minimal image**, source in **`backstage/`** in this repo (scaffolded
   with `@backstage/create-app` 0.9.3). Changes against the scaffold, and no
   others:
   1. add `@backstage/plugin-auth-backend-module-oidc-provider` to the backend;
   2. add a frontend module with the OIDC API ref and sign-in page
      ("Sign in using Pocket ID");
   3. remove `@backstage/plugin-auth-backend-module-guest-provider` (guest
      sign-in is **off**) and the Kubernetes plugin (backend + frontend; no
      clusters are configured, and it would need RBAC);
   4. `app-config.production.yaml` reads every host, URL and secret from env.
   GitHub Actions (`.github/workflows/backstage-image.yml`, modelled on
   ADR-011's `devcontainer-prebuild.yml` but one amd64 job, since the nodes
   are x86) builds and pushes **`ghcr.io/vymarkov/backstage:sha-<7>`** with
   `GITHUB_TOKEN`. The tag is immutable. Values pin one `sha-*` tag; `latest`
   is never deployed. The package is **public** (decided by Vitaly,
   2026-10-21; the image holds no secrets), so no pull secret is needed.
3. **UI login = Pocket ID OIDC only.** Terraform Layer 3
   (`terraform/pocketid-oidc.tf`) creates group **`backstage-users`** and
   client **`backstage`** (callback
   `{BACKSTAGE_URL}/api/auth/oidc/handler/frame`). It also seeds
   `Secret/backstage-oidc` (`client_id` / `client_secret`) as a
   `kubernetes_secret_v1`. This is the documented ADR-005 / ADR-007 exception
   for OIDC client secrets. Sign-in resolver
   **`emailMatchingUserEntityProfileEmail`**: only users with a `User` entity
   in the catalog whose email matches can sign in. Pocket ID refuses
   non-members of `backstage-users` before that. Backstage pods reach Pocket
   ID the same way Coder pods do: through the Tailscale Ingress hairpin plus
   the `ts.net` DNS forward (`docs/coder-platform.md`).
4. **Postgres = shared CNPG cluster `postgresql`**, managed role
   **`backstage` with `createdb: true`** (Vitaly's choice), password from a
   `SopsSecret`. Backstage creates its own `backstage_plugin_*` databases.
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
   `vymarkov` (email **vitaly@lazyorange.xyz**, the same as in Pocket ID)
   and two `metadata.links`: **Open in Coder** (template `kubernetes`,
   parameter `git_repo`) and **Open in Codespaces**. The repo is private, so
   `integrations.github` uses a **fine-grained PAT**: repository
   `vymarkov/k8s-homelab` only, **Contents: read** (plus the mandatory
   Metadata: read). The PAT is stored in a `SopsSecret`. No GitHub App:
   GitHub Apps are built for organization repos, and the Coder GitHub App
   (ADR-009) has other permissions and stays separate.
6. **Secrets**: `SopsSecret` for the DB role password, the DB password copy
   in `backstage`, `AUTH_SESSION_SECRET` and the GitHub PAT. The only
   Terraform-seeded Secret is `backstage-oidc` (Decision §3).
7. **Exposure**: Terraform-owned `kubernetes_ingress_v1` (class
   `tailscale`, `local.tailscale_ingress_annotations`), host
   **`backstage${ts_suffix}`**. A Terraform `backstage-public` ConfigMap
   carries `BACKSTAGE_BASE_URL` and the Pocket ID metadata URL, so Git
   values stay the same on every cluster (Coder `coder-public` pattern).
   The chart ingress stays disabled. Everything is gated by
   `var.backstage_enabled` (default `false`).
8. **Test on k3d only, on Vitaly's own machine** (worker
   `homelab-cursor-agent-prod-0`), never on a cloud machine. Prod sees
   nothing until the PR merges and `backstage_enabled = true` is applied.

### Deploy order

```mermaid
flowchart TB
  tf["TF: namespace + backstage-public + Ingress (backstage_enabled)"] --> l3["TF Layer 3: backstage-users + client backstage + Secret backstage-oidc"]
  idp["5 Pocket ID Healthy"] --> l3
  role["0 CNPG role backstage CREATEDB + 4 role SopsSecret"] --> app
  sec["5 app-backstage-secrets (session, DB password, GitHub PAT)"] --> app
  l3 --> app["10 app-backstage (Helm 2.10.2, image sha-*)"]
  img["CI: ghcr.io/vymarkov/backstage:sha-*"] --> app
```

Waves are a convention (ADR-006). Hard order: keep `app-backstage`
`enabled: "false"` until the role, the secrets and `Secret/backstage-oidc`
exist.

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
`CREATEDB`). **Not chosen**: Vitaly prefers the upstream default (one
database per plugin). Switching later means a fresh start or a data move.
Stage 1 holds no data that cannot be rebuilt from Git.

### Roadie or Port (SaaS)

Hosted portals. They cannot reach tailnet-only Coder / Pocket ID without
their agents, they cost money, and they move data outside the lab.
**Rejected.**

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
- The catalog file is the same on every cluster, so its Coder link points at
  the prod Coder host even on k3d.
- PAT expiry breaks catalog refresh (the UI keeps the last good data).

### Authentication / OIDC

| Item | Value |
| --- | --- |
| Group | `backstage-users` |
| Client id | `backstage` |
| Callback | `{BACKSTAGE_URL}/api/auth/oidc/handler/frame` where `BACKSTAGE_URL = https://backstage${ts_suffix}.<tailnet>.ts.net` |
| Issuer / metadata | `https://pocket-id${ts_suffix}.<tailnet>.ts.net/.well-known/openid-configuration` |
| Cluster Secret | `backstage-oidc` (`client_id` / `client_secret`) via TF |
| Resolver | `emailMatchingUserEntityProfileEmail` |
| Guest | off (module removed) |

### Future (stage 2, each needs its own ADR or amendment)

- **GitHub Actions plugin**: needs the GitHub auth provider (a GitHub OAuth
  App) as an extra, non-sign-in provider.
- **`@coder/backstage-plugin-coder`**: only once it leaves alpha and issue #142
  is fixed. Needs `CODER_OAUTH2_PROVIDER_ENABLE=true` on Coder (ADR-007
  amendment) and a Coder OAuth2 app.
- **Codespaces plugin**: not before it is maintained again (last release
  2024-03).
- **GitHub discovery** for more repos (`catalog-backend-module-github`).

## Implementation notes

Spec: `docs/superpowers/specs/2026-10-21-backstage-design.md`.

| Phase | Work | Done when |
| --- | --- | --- |
| A | `backstage/` app + CI workflow | `ghcr.io/vymarkov/backstage:sha-*` exists |
| B | TF: `backstage.tf`, variable, Layer 3 client; CNPG role; SopsSecrets; `features.yaml` entries `enabled: "false"`; `catalog-info.yaml` | PR green, nothing enabled |
| C | k3d on `homelab-cursor-agent-prod-0`: apply `examples/complete`, point Argo at a throwaway test branch (spec §6) | Acceptance checks pass |
| D | Merge (Vitaly's approval), prod `backstage_enabled = true`, flip `enabled: "true"` | Same checks on prod |
