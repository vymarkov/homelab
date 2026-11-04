# ADR-024: Backstage entity card for the signed-in user's Coder workspaces

- Status: Proposed
- Date: 2026-10-28
- Deciders: Vitaly Markov
- Related: [ADR-005](ADR-005-sops-in-cluster.md) (SOPS / TF-seeded Secrets), [ADR-007](ADR-007-coder-platform-k8s.md) / [ADR-008](ADR-008-coder-templates-k8s.md) / [ADR-009](ADR-009-coder-github-external-auth.md) (Coder), [ADR-018](ADR-018-backstage.md) / [ADR-019](ADR-019-shared-platform-namespaces.md) / [ADR-021](ADR-021-backstage-kubernetes-plugin.md) (Backstage), [ADR-022](ADR-022-backstage-argocd-plugin.md) (Argo CD plugin, token-as-Secret pattern), [ADR-015](ADR-015-stakater-reloader.md) (Reloader), [ADR-023](ADR-023-mailpit-k3d.md) (k3d sandbox)

> **Numbering:** the brief asked for "ADR-023", but `docs/decisions/ADR-023-mailpit-k3d.md` is already on `master` (`eb41518`). No open PR claims 024, so this record is **ADR-024**. Link targets above match files on `master`.

## Context

The `k8s-homelab` Component page already has an "Open in Coder" link (`catalog-info.yaml`) that starts a new workspace from the `kubernetes` template with `param.git_repo=https://github.com/vymarkov/k8s-homelab.git`. Nothing in Backstage shows which workspaces **already exist** for a repository, so you open Coder, search, and often create a duplicate.

Vitaly's requirement (2026-10-28):

> «За обома разом щоб показував тільки workspaces для того користувача який відкрив карту сервісу»

The card filters by **both** the entity's repository **and** the signed-in user. It shows only the running workspaces that the person viewing the card owns, for that card's repo.

Constraints (from the brief and earlier ADRs):

- The browser never receives a Coder token. Coder is called only from a Backstage **backend** route.
- The token has the smallest scope that works. Terraform delivers it as a Kubernetes Secret, the same way ADR-022 delivers `backstage-argocd`.
- The plugin is a local workspace package in the Backstage image source (`backstage/`).
- Verify on the k3d `homelab-sandbox` first. Agents never apply prod or DR. No `prevent_destroy`.
- Each cluster runs its own Backstage (prod, DR, k3d). Coder runs on prod only, so the Coder URL must be optional per cluster and the card must degrade gracefully when it is not set.

### Findings

Sources: `master` @ `eb41518` (read via the GitHub API), Coder **v2.37.3** source (the version pinned for `platform-coder` in `argocd/features.yaml`), and `coder/terraform-provider-coderd` v0.0.30.

- **F1 Identity on the Backstage side.** The sign-in resolver is `emailMatchingUserEntityProfileEmail`, so a signed-in user is `user:default/<name>` and its User entity carries `spec.profile.email`. For example, `user:default/vymarkov` has `vitaly@lazyorange.xyz`. Permissions are disabled (`permission.enabled: false`). A backend plugin gets the caller's `userEntityRef` from `httpAuth.credentials(req, { allow: ['user'] })`.
- **F2 Identity on the Coder side.** Coder logs in through the same Pocket ID issuer (`CODER_OIDC_ISSUER_URL`, scopes `openid,profile,email,offline_access`). `CODER_OIDC_USERNAME_FIELD` is **not set**, so it defaults to `preferred_username`. If that value is missing or invalid, Coder derives the username from the email (`codersdk.UsernameFrom`, normalised). The Coder username is therefore *usually* the Pocket ID username, but it is not guaranteed to match the Backstage entity name. **The email is the only stable join key.**
- **F3 Users by email.** In v2.37.3, `GET /api/v2/users?q=email:<email>` is an **exact** match (`ExactEmail` in `searchquery.Users`). `username:` is also exact.
- **F4 Workspace filter.** `GET /api/v2/workspaces?q=…` supports these filters:
  - `owner:<username>`: case-insensitive.
  - `status:<status>`: applies to the latest build.
  - `param:"<name>=<value>"`: matches the **latest build's** parameter, exact and case-insensitive.
  - The whole query is lower-cased. A value that contains `:` (any URL) **must be quoted**, or the parser fails with "can only contain 1 ':'".
  - Repeating `param:` for the same name produces an OR (EXISTS join). This was **read from the SQL only and not yet executed** (test T3).
- **F5 Repo parameter.** The `kubernetes` template (`coder/templates/kubernetes/main.tf`) has a mutable `coder_parameter "git_repo"`. Its default is `https://github.com/vymarkov/k8s-homelab.git` (with `.git`), and empty means no clone. Because the parameter is mutable, a workspace's repo can change. F4 matches the latest build, which is what we want.
- **F6 Roles.** In v2.37.3, **Auditor cannot read workspaces**. **Template Admin** has site-wide `workspace:read` plus user, group and org read, and also template, file and provisioner **write**. Owner has everything. Custom roles appear to need a Premium licence (**unverified**). No built-in role is read-only on workspaces.
- **F7 Token scopes.** v2.37.3 has user-requestable API key scopes, including `workspace:read` and `user:read` (`scopes_catalog.go`). A token is limited to the intersection of its scopes and its user's roles. So a Template Admin user with a `workspace:read user:read` token cannot write templates through that token. CLI flags `--scope` (repeatable), `--lifetime`, `--user` are in v2.37.3 `cli/tokens.go` (also 2.34.7). **Unverified live:** whether the list endpoint also needs `template:read` or `organization:read` (test T2). Copy-paste commands: [backstage-coder-token.md](../backstage-coder-token.md).
- **F8 Token lifetime.** `CODER_MAX_TOKEN_LIFETIME` and the admin maximum are both `8760h`, so a token lasts **at most one year** and needs yearly rotation.
- **F9 Terraform cannot mint a Coder token today.** `coderd` provider v0.0.30 has `coderd_user`, `coderd_group`, `coderd_template`, `coderd_organization`, `coderd_license`, `coderd_provisioner_key`, … but **no API-token resource**. The `coderd` provider also needs a healthy Coder API at plan time. That is the same ordering problem that keeps `coderd_template` commented out (ADR-008). `var.coderd_api_token` is already a hand-minted SOPS tfvar.
- **F10 Repo identity of catalog entities.** Every entity comes from one location, `blob/master/catalog-info.yaml`. None sets `github.com/project-slug` or an explicit `backstage.io/source-location`. As a result **every Component** (`argocd`, `atuin`, `coder`, `pocket-id`, `backstage`, …) gets the auto source-location `url:https://github.com/vymarkov/k8s-homelab/tree/master/`. A card keyed on source-location alone would show k8s-homelab workspaces on all of them.
- **F11 Per-cluster topology.** On prod, Coder's Service is `coder.coder.svc` port 80 (`terraform/coder.tf`), and the browser URL is `https://coder.tailc64409.ts.net` (`local.coder_access_url`). The k3d sandbox has `coder_enabled = true` by default (`examples/complete/variables.tf`), so a sandbox Coder probably exists at `coder-<suffix>`. **Unverified live.** Its Pocket ID callback list points only at the prod URL, so OIDC login to the sandbox Coder probably fails, but password login is not disabled. DR passes `var.coder_enabled` through, and DR runs no workspaces.
- **F12 Backstage source layout.** The root `package.json` workspaces are `packages/*` and `plugins/*`, and `backstage/plugins/README.md` says to use `yarn new`. **However, `backstage/Dockerfile` stage 1 copies only `packages`**, so a plugin under `plugins/` would be missing from the install skeleton. This PR adds `COPY plugins plugins` and the matching `find … -exec rm` line.
- **F13 Wiring precedent.** ADR-022 delivers a ConfigMap (`app-config.argocd.yaml` via `extraAppConfig`) and a Secret (env through an `optional: true` `secretKeyRef`). Stakater Reloader annotations list both. The ConfigMap `depends_on` the Secret to avoid the reloadOnCreate race. Image builds use `workflow_dispatch` on `.github/workflows/backstage-image.yml`.

## Decisions

Vitaly, 2026-10-28:

1. **Number this ADR-024** (ADR-023 is Mailpit).
2. **Token is hand-minted once** and stored in SOPS. Terraform only creates the Secret/ConfigMap from `backstage_coder_token`. Yearly rotation is a runbook, not a Terraform resource.
3. **Token owner is a Template Admin user**, token scope `workspace:read user:read`, **not Owner**.
4. **Map Backstage user to Coder user by exact email lookup** (`/api/v2/users?q=email:…`), not by name.
5. **Repo from the explicit annotation `coder.com/git-repo`**, with `github.com/project-slug` as fallback and `backstage.io/source-location` only as opt-in.
6. **Running workspaces only by default**, optional `+N stopped` count.
7. **When Coder is not configured** (DR, k3d without Coder) **the card hides**.
8. **Sandbox Coder is tested with password users**, since OIDC callbacks list only the prod URL.
9. **Cache 30 s** for workspace lists, **10 min** for the email lookup.
10. **One PR** holds this ADR and the implementation. The earlier three-PR split (ADR → plugin → infra) is cancelled.

## Decision

1. **Two local packages under `backstage/plugins/`, shipped in this PR with the ADR:**
   - `@internal/plugin-coder-workspaces-backend`: a new-backend-system `createBackendPlugin` with pluginId `coder-workspaces`.
   - `@internal/plugin-coder-workspaces`: a new-frontend-system plugin that exports one `EntityCardBlueprint` card.
   - A shared types file lives in the frontend package. A `-common` package is not needed yet.
   - Wiring: add the backend with `backend.add(import('@internal/plugin-coder-workspaces-backend'))`, add the frontend to `createApp({ features: [...] })` in `App.tsx`, and fix the Dockerfile (F12).

2. **One backend route, user-bound:** `GET /api/coder-workspaces/v1/workspaces?entityRef=<kind:ns/name>`.
   - It accepts **user credentials only** and rejects service or anonymous callers.
   - The browser sends **only** the entity ref. The backend loads the entity from the catalog itself and derives the repo (step 4), so a user cannot probe arbitrary repos or owners.
   - The owner is **never** taken from the request. It is always derived from the caller's credentials (step 3).

3. **User mapping, from Backstage to Coder:** `userEntityRef` → catalog User → `spec.profile.email` → `GET /api/v2/users?q=email:"<email>"` → `username`.
   - Exactly one result is required. Zero results gives state `no-coder-user`. More than one gives an error, though Coder keeps emails unique, so this should not happen (**unverified**).
   - We do not assume the Backstage entity name equals the Coder username (F2).

4. **Repo derivation, in priority order, per entity:**
   1. Annotation `coder.com/git-repo` (new, opt-in). It holds a full clone URL.
   2. `github.com/project-slug`, converted to `https://github.com/<slug>`.
   3. No fallback to `backstage.io/source-location` by default (F10). It can be enabled with `coder.workspaces.sourceLocationFallback: true`.
   - The card's entity `filter` shows it only when (1) or (2) is present.
   - In this repo, only the `k8s-homelab` Component gets `coder.com/git-repo: https://github.com/vymarkov/k8s-homelab.git`. Other Components (`argocd`, `atuin`, `coder`, `pocket-id`, `backstage`) are workloads in this same Git repo (F10), not separate clone URLs.

5. **Normalisation:**
   - Strip a `url:` prefix and any `/tree/<ref>/…` or `/blob/<ref>/…` suffix.
   - Force `https://`. Convert `git@github.com:o/r` to `https://github.com/o/r`.
   - Lower-case the value (Coder does this anyway, F4), strip trailing `/`, strip `.git`.
   - Query **both** variants in one call, quoted (F4):

     ```
     owner:<username> status:running param:"git_repo=https://github.com/o/r" param:"git_repo=https://github.com/o/r.git"
     ```

   - If T3 shows that repeated `param:` is AND rather than OR, make two calls and merge them by workspace id.

6. **What the card shows:** the user's **running** workspaces for that repo. For each one it shows:
   - name
   - template display name
   - an "outdated" badge
   - last used
   - a link to `<externalUrl>/@<owner>/<workspace>`

   It also keeps the existing "Open in Coder" (create) action. Optionally, the card can show a "+N stopped" count, controlled by `coder.workspaces.statuses`, default `[running]`.

7. **Config, optional per cluster** (`app-config.coder.yaml`, generated by Terraform):

   ```yaml
   coder:
     baseUrl: http://coder.coder.svc.cluster.local      # backend → Coder, in-cluster
     externalUrl: https://coder.tailc64409.ts.net        # links shown to the browser
     workspaces: { statuses: [running], cacheTtlSeconds: 30 }
   ```

   - The token comes from env `CODER_SESSION_TOKEN`. In config this is `coder.token: ${CODER_SESSION_TOKEN}`, declared `@visibility secret`. `externalUrl` is the only key with frontend visibility.
   - If `coder.baseUrl` or the token is absent, the backend logs one line at start-up and the route returns `200 {"state":"disabled"}`. It does not return a 5xx.
   - The frontend **hides the card** when the state is `disabled`. On DR and k3d-without-Coder the page therefore looks the same as today.

8. **Token, smallest scope that works:**
   - A dedicated Coder user `backstage` with **Template Admin** (F6). It uses login type `none` if available, or else a random password that is never used. If OSS service accounts are available, use one (**unverified**).
   - Its API token is scoped `workspace:read user:read` (F7) with lifetime `8760h` (F8).
   - Owner is **not** used.
   - Because Terraform cannot mint Coder tokens (F9), the token is **hand-minted once** and stored as SOPS tfvar `backstage_coder_token`. Terraform writes it into the Secret, following the ADR-005 seed exception, as `backstage-github` / `coderd_api_token` already do.
   - Do **not** put the value in Git. This PR does not edit `terraform.enc.tfvars` or `examples/complete/secrets.enc.yaml`. Add the key at apply time:
     - prod/DR SOPS tfvars: `backstage_coder_token = "…"`
     - k3d `examples/complete/secrets.enc.yaml`: `backstage.coder_token` (optional; missing → plugin stays disabled)
   - The `backstage` Coder user itself may later move to `coderd_user` once the coderd ordering issue (F9) is solved for templates. That is out of scope here.

9. **Terraform** (`terraform/backstage.tf`, ADR-022 pattern):
   - `local.backstage_coder_enabled = var.backstage_enabled && var.coder_enabled && var.backstage_coder_token != ""`.
   - Secret `backstage-coder` in `platform-apps`, with key `CODER_SESSION_TOKEN` and `count = enabled ? 1 : 0`.
   - ConfigMap `backstage-coder`, with key `app-config.coder.yaml`, created whenever `backstage_enabled` so the `extraAppConfig` mount never dangles. It contains `coder: {}` when disabled and `depends_on` the Secret.
   - `baseUrl` is built from the in-cluster Service. `externalUrl` = `local.coder_access_url`.
   - New variable `backstage_coder_token` (sensitive, default `""`), wired through `examples/disaster-recovery/` and `examples/complete/` the same way `coderd_api_token` is.
   - No `prevent_destroy`.

10. **Argo values** (`argocd/apps/backstage/values.yaml`):
    - Add `backstage-coder` to both Reloader annotation lists.
    - Add an `optional: true` `secretKeyRef` for `CODER_SESSION_TOKEN`.
    - Add an `extraAppConfig` entry for `app-config.coder.yaml`.
    - Image tag/digest stay on the current pin until Vitaly dispatches `.github/workflows/backstage-image.yml` (out of scope for this PR).

11. **Caching** (in-memory, per pod; Backstage runs one replica with `Recreate`):
    - email → username: 10 min.
    - (username, repo) → workspace list: 30 s.
    - In-flight requests for the same key are de-duplicated.
    - No negative caching of errors. `no-coder-user` is cached for 60 s.
    - At homelab scale this keeps Coder load trivial, well under Coder's per-user API rate limit.

12. **Failure modes:** every row returns a typed `state` that the card renders. None crashes the entity page.

    | Condition | Backend | Card |
    |---|---|---|
    | No `baseUrl`/token (DR, k3d without Coder) | `disabled` | hidden |
    | Coder unreachable / > 3 s timeout | `unavailable`, logged warn | "Coder unreachable" + retry |
    | 401 (token expired/revoked, F8) | `unauthorized`, logged error with rotation hint | "Coder token invalid — see ADR-024 runbook" |
    | 403 (scope insufficient) | `forbidden`, logged error | same as 401 |
    | Email not found in Coder | `no-coder-user` | "No Coder account for <email>" + Open in Coder |
    | User entity has no email | `no-email` | short hint |
    | Entity has no repo annotation | card not rendered (filter) | — |
    | Zero matching workspaces | `ok`, `[]` | "No running workspaces" + Open in Coder |

## Alternatives considered

### Call Coder from the browser with the user's own Coder session

**Rejected.** This would put a Coder token in the browser, which breaks the hard constraint. It also needs a cross-origin session and CORS on Coder.

### Per-user Coder tokens via Coder as an OAuth2 provider (`owner:me`)

**Rejected for now.** This is the cleanest least-privilege model, because each user sees only what Coder already lets them see. But it needs Coder's OAuth2-provider feature (experimental, licence status **unverified**), a second Backstage auth provider, and per-user token storage. Revisit if more than one human uses Coder.

### Owner-role token

**Rejected.** An Owner token grants full write on the whole deployment. Template Admin with a `workspace:read user:read`-scoped token gives the same read result with far less blast radius (F6, F7).

### Auditor-role token

**Rejected.** Auditor cannot read workspaces in v2.37.3 (F6).

### Map users by Backstage entity name = Coder username

**Rejected.** It holds today only by coincidence (F2). The email lookup costs one cached call.

### Use `backstage.io/source-location` as the default repo source

**Rejected.** Every Component in this repo resolves to k8s-homelab (F10), so the card would show the same workspaces on `atuin`, `pocket-id`, and so on. It is still available as an opt-in fallback for future multi-repo catalogs.

### Mint the token in Terraform (`restapi`/`http` provider or `local-exec`)

**Rejected for now.** There is no first-party resource (F9). A `data "http"` POST would mint a new token on every plan, and a third-party REST provider adds a new provider plus the same Coder-health ordering problem. Revisit if `coderd` gains a token resource.

### Community `@coder/backstage-plugin-coder`

**Rejected.** It targets the legacy frontend system. It authenticates in the browser with a token each user pastes in, and it does not join on Backstage identity.

## Consequences

- Positive:
  - The service page answers "do I already have a workspace for this repo?" without opening Coder.
  - Coder credentials stay server-side.
  - DR and the sandbox look unchanged when Coder is absent.
- A Template Admin account exists for a machine user. The token's scopes are the only barrier against template writes, so a leaked token is still only `workspace:read user:read` (**confirm in T2**).
- Yearly manual rotation (F8). A 401 shows up in the card and in logs; it is not silent.
- One more SOPS tfvar and one more Secret/ConfigMap pair in `platform-apps`, the same shape as ADR-022.
- The Backstage image gains two workspace packages and a Dockerfile change (F12). Every Backstage upgrade now also has to type-check our plugin.
- A workspace whose `git_repo` was edited to another repo moves cards automatically, because matching is on the latest build (F5).
- Image publish is a later step. Until Vitaly dispatches the image workflow and pins the new `sha-*` / digest, prod still runs the previous image (no card).

## Rollout and rollback

Agents apply only to k3d. Vitaly applies prod. DR stays disabled until Coder exists there. This PR is ADR + plugin + Terraform/Helm/catalog; it does **not** dispatch the image build, run k3d, or apply prod/DR.

1. **This PR:** ADR-024, `backstage/plugins/*`, app wiring, Dockerfile, unit tests, Terraform Secret/ConfigMap/variable, Argo values, `coder.com/git-repo` on `k8s-homelab`. Merge does not change the running image until a later pin.
2. **Image (Vitaly, later):** `workflow_dispatch` on `.github/workflows/backstage-image.yml`, then bump `argocd/apps/backstage/values.yaml` tag/digest.
3. **k3d sandbox:** `just provision homelab-sandbox-101` with the sandbox token in `examples/complete/secrets.enc.yaml` (`backstage.coder_token`). Test Coder with **password users** (OIDC callbacks list only prod). Run the test plan.
4. **Prod (Vitaly):** follow [backstage-coder-token.md](../backstage-coder-token.md) (create Template Admin user `backstage`, mint the scoped token, SOPS, `terraform apply`). Reloader restarts Backstage; sync `app-backstage` if the image pin also moved.

**Rollback:**
- Set `backstage_coder_token = ""` and apply. The Secret is removed, the ConfigMap becomes `coder: {}`, Reloader restarts the pod, and the card hides itself.
- Or revert the image tag.
- Revoke the token in Coder (`coder tokens delete backstage`).
- No data migrations are involved.

## Token rotation runbook

Step-by-step (including `--user backstage`, which **is** in v2.37.3 `cli/tokens.go`): [backstage-coder-token.md](../backstage-coder-token.md) §7.

1. As Owner: mint `backstage-<yyyy>` with `--lifetime 8760h --scope workspace:read --scope user:read --user backstage` into a 0600 file (do not print it).
2. Put the new value into SOPS tfvars `backstage_coder_token`. `terraform apply` updates Secret `backstage-coder`, and Reloader restarts Backstage.
3. Check that the card loads, then `coder tokens delete` the old name.
4. Set a reminder about 11 months out. The card shows `unauthorized` if this is missed.

## Test plan

All tests run on **k3d `homelab-sandbox-101`**, never on prod or DR. This PR did **not** run T1–T9 or the image build.

| # | Item | Status |
|---|---|---|
| T1 | Sandbox Coder is reachable in-cluster from `platform-apps` (`curl http://coder.coder.svc/api/v2/buildinfo`); version 2.37.3 | Pending |
| T2 | Template Admin user + `workspace:read user:read` token: `GET /api/v2/workspaces?q=…` and `GET /api/v2/users?q=email:…` succeed; `POST /templates…` with the same token is **denied** | Pending |
| T3 | Two workspaces (`…/k8s-homelab` and `…/k8s-homelab.git`) are both returned by the double-`param:` query; a third with another repo is not (OR semantics, F4) | Pending |
| T4 | Two users, A and B, each with a workspace on the same repo: A's card shows only A's, B's card only B's | Pending |
| T5 | Stopped workspace not shown (default `statuses: [running]`) | Pending |
| T6 | `atuin` (no annotation) shows no card; `k8s-homelab` does | Pending |
| T7 | Token removed → card hidden, no 5xx in backend logs; wrong token → `unauthorized` state | Pending |
| T8 | Coder scaled to 0 → `unavailable` within ~3 s; entity page otherwise unaffected | Pending |
| T9 | Browser devtools: no Coder token in any response, config bundle or local storage | Pending |
| T10 | `yarn tsc`, `yarn test` for both plugins; image builds with the Dockerfile change; `scripts/check-backstage.sh` passes | Offline tsc/lint/tests + `check-backstage.sh` in this PR; image build **not** run |
