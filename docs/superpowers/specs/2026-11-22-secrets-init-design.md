# Design: secret templates, `just secrets-init`, URI-only DB connections, secrets inside the app Application (#119)

- Date: 2026-11-22
- Issue: [#119](https://github.com/vymarkov/k8s-homelab/issues/119)
- Parent: [ADR-034](../../decisions/ADR-034-public-homelab-repo.md) Phase 3, §4
- Size: **project** (stepped up from "small change" twice: Backstage fix, then
  merging the secrets Applications). One PR, by owner decision.

## Intent and why

1. A stranger with a fresh clone and their own age key must be able to produce a
   working secrets set with one command (#119). Today all 14 `SopsSecret` CRs in
   `argocd/` are encrypted to the owner's single age key.
2. **Any single app must be re-pointable at another database (AWS, Google, another
   cluster) by changing one full URI and nothing else** (owner's main goal).
   That is why every DB connection is a URI (new `AGENTS.md` hard rule).
3. A secret and the app that consumes it should deploy as one unit, not as a
   separate Application (owner request).

## Goals

- `just secrets-init` writes a decryptable `*.enc.yaml` next to every template,
  using the user's own age key; never overwrites an existing file (ADR-005
  password continuity).
- Every app's DB connection is one `postgresql://` URI in one Secret key, with
  no DB host/port/user/name anywhere else; per-app override at init time.
- The 5 `*-secrets` Applications are gone; each app's secrets sync inside the
  app's own Application, with no deletion or churn of live Secrets.
- Per-app Secret contract (name, namespace, keys, source) is documented.
- The public repo ships no `*.enc.yaml`.

## Non-goals

- No separate values repo / consumer multi-source (Phase 5, #121). The new third
  source points at the **same** code repo.
- No `examples/minimal`, no public CI (Phase 4, #120).
- No age key rotation decision (owner's call after migration).
- No removal of CNPG roles/`Database` CRs for apps moved to an external DB.
- `examples/*/secrets.enc.yaml` and Terraform bootstrap secrets are untouched.
- Backstage image digest bump and dropping `POSTGRES_PASSWORD` are a post-merge
  follow-up (image cannot exist before merge).

## Anti-goals

- A placeholder `SopsSecret` ever applied by Argo.
- Generated secrets printed to stdout/logs.
- A live Secret deleted or its password regenerated during the Application merge.
- Backstage losing DB access between merge and the image bump.

## Approaches

**Where `secrets-init` writes (chosen: 1).**
1. Next to templates in `argocd/...` (works from a fork now, no new repo).
   Cost: needs a guard that `*.enc.yaml` never reaches the public copy.
2. Separate values repo: right long-term, needs Phase 5. Rejected for now.
3. Local-only, uncommitted: breaks GitOps (ADR-033). Rejected.

**Merging secrets into the app Application (chosen: A).**
- A. New optional `secretsPath` field in `features.yaml`; the ApplicationSet adds a
  third source (directory) to helm apps. ADR-034 §3 already plans this field.
- B. Convert each app to a directory/kustomize source (Homepage style). Bigger
  rewrite, loses the bjw-s `app-template` chart sourcing. Rejected.
- C. Keep separate Applications. Rejected by owner.

## Design

### 1. Templates

For each of the 14 `argocd/**/sopssecret-*.enc.yaml`, add
`sopssecret-*.yaml.example` in the same directory (same `SopsSecret` shape:
name, namespace, `Replace=true` annotation, labels/type) with placeholders.
`.yaml.example` is deliberate: directory sources apply every `*.yaml|yml|json`,
so ADR-034's `*.example.yaml` would be applied with placeholders. ADR text is
updated.

Placeholders (closed set, validated by a check): `@GEN:password:<id>` (random,
shared per id), `@GEN:secret:<id>` (random token), `@USER:<NAME>` (supplied or
empty, e.g. `SMTP_PASSWORD`). Usernames and URI shapes come from CNPG role
definitions and app config in Git; the two things Git cannot show (OneTimeSecret
`..._MIGRATIONS` user, exact `sslmode`/params) are copied from the owner's
decrypted values (owner key is in this environment; values are not printed).

### 2. `just secrets-init` (`scripts/secrets-init.sh`)

1. Require `sops`, `age`, `openssl` (in `devbox.json`).
2. Recipient: `AGE_RECIPIENT`, else `age-keygen -y ~/.config/sops/age/keys.txt`;
   clear error if neither.
3. Encrypt with an explicit `sops -e --age <recipient>` plus
   `--encrypted-regex '^(data|stringData)$'`, so the recipient always wins over
   any existing `.sops.yaml` (this repo's file holds the owner's key). Create a
   `.sops.yaml` (same rule/regex) only if absent, so later `sops` edits work. If
   an existing `.sops.yaml` names a different recipient, print a warning that
   later `sops` edits will use that file's key, and do not modify it.
4. Generate per-id values once per run, render, `sops -e` to `*.enc.yaml`; skip
   and report existing targets.
5. Output: file names and created/skipped counts only.
6. Covers all 14 templates, not only app URIs. Role Secrets
   (`postgresql-*-role`) are always generated, even when `<APP>_DATABASE_URI` is
   set (the CNPG role stays consistent; harmless). `postgresql-app` /
   `postgresql-superuser` / `homepage-auth` / `pocket-id-encryption` /
   `backstage` `AUTH_SESSION_SECRET` and OneTimeSecret's secrets are
   `@GEN:password`/`@GEN:secret` (required, generated); only `SMTP_PASSWORD` is
   `@USER`. Required `@USER:` unset: non-zero exit. Optional ones (`SMTP_PASSWORD`;
   OneTimeSecret is optional): empty string.
7. Per-app override: `<APP>_DATABASE_URI` (`ATUIN`, `POCKETID`, `CODER`,
   `BACKSTAGE`, `ONETIMESECRET`; `ONETIMESECRET_DATABASE_URI_MIGRATIONS`
   defaults to the same value) is written verbatim; the in-cluster password is
   not used for that app. Default is the in-cluster CNPG URI.

### 3. DB connections are URIs

Audit (grep over `argocd/`, `helm/`, `terraform/`, `coder/`, plus manifests):

| App | URI Secret key | Other DB coupling | Change |
| --- | --- | --- | --- |
| Atuin | `atuin-db` / `ATUIN_DB_URI` | role + `Database` CR | none |
| Pocket ID | `pocket-id-db` / `DB_CONNECTION_STRING` | role + `Database` CR | none |
| Coder | `coder-db-url` / `url` -> `CODER_PG_CONNECTION_URL` | role + `Database` CR | none |
| OneTimeSecret | `AUTH_DATABASE_URL`, `AUTH_DATABASE_URL_MIGRATIONS` | role + `Database` CR | none |
| Backstage | `backstage-env` / `POSTGRES_PASSWORD` only | host+user hardcoded in image `app-config.production.yaml`; role `createdb: true`, no `Database` CR | **yes** |

No other app references Postgres. `postgresql-app`/`-superuser` are CNPG-internal.

Backstage, in this PR: `app-config.production.yaml` `backend.database.connection:
${POSTGRES_URL}` (each plugin must still get `backstage_plugin_<id>`; proven on
k3d, not assumed); template ships **both** `POSTGRES_URL` and `POSTGRES_PASSWORD` (same shared
password id) until the image bump, so a stranger on the current image keeps DB
access; the password key is dropped in the follow-up. Owner `backstage-env` gets
`POSTGRES_URL` **added** next to `POSTGRES_PASSWORD` (edited with `sops`). Post
merge: bump the image digest, then drop `POSTGRES_PASSWORD`. Against an external
DB the URI's user needs `CREATEDB` (or the plugin DBs pre-created); documented
in the contract.

### 4. Secrets inside the app Application

Today `features.yaml` has 5 directory Applications for secrets:
`app-atuin-secrets`, `platform-pocket-id-secrets`, `platform-coder-secrets`,
`app-backstage-secrets`, `app-onetimesecret-secrets` (Homepage already keeps its
`SopsSecret` inside its own kustomize app).

- `argocd/bootstrap/applicationset.yaml`: for `sourceKind: helm`, when a row sets
  `secretsPath`, append `{repoURL: codeRepoUrl, targetRevision: codeRevision,
  path: secretsPath}`. Rows without it render exactly as today.
- `features.yaml`: add `secretsPath` to the 5 helm apps, delete the 5 secrets
  rows. Overlays and profiles updated: `features.prod.yaml`, `features.k3d.yaml`,
  `disaster-recovery-test.yaml`.
- Ordering: ApplicationSet cross-Application waves are only convention
  (ADR-006); inside one Application the pod simply retries until the operator
  materializes the Secret, so no new resource wave annotations are added
  (re-annotating owner `*.enc.yaml` would force a `sops` re-encrypt because the
  MAC covers all values). To be confirmed on k3d.
- **Migration safety.** The ApplicationSet has `preserveResourcesOnDeletion:
  true`, so removing the 5 Applications must not prune their resources. The
  resources are then adopted by the merged Application. Must be shown on k3d
  with a live Secret before/after (same UID, no deletion event).
- **Fallback (owner decision):** if adoption of resources from an old `*-secrets`
  Application fails or any live Secret would be deleted/recreated, **stop and ask
  the owner** before continuing; no relabeling or per-app split without approval.
- Risks to prove on k3d: adoption of resources previously owned by another
  Application (tracking labels); `Replace=true` on `SopsSecret` together with the
  helm apps' app-level `ServerSideApply=true`; `createNamespace` consistency
  between source kinds; the app `enabled` flag now also gates its secrets.
- Update every reference: `scripts/check-backstage.sh` (asserts
  `app-backstage-secrets`), `docs/coder-platform.md`, `docs/oidc-pocket-id.md`,
  `AGENTS.md`, and a check that every helm app with a `secretsPath` has a
  directory that exists.

### 4b. Reloader coverage for URI swaps (owner chose: wire it in this PR)

Reloader watches only `homepage` and `platform-apps`
(`argocd/platform/reloader/values.yaml`). Backstage and OneTimeSecret live in
`platform-apps` and are covered. Atuin (`atuin`), Coder (`coder`) and Pocket ID
(`pocket-id`) are not, and have no Reloader annotations, so a URI swap would
not restart them. Fix: add the namespace to the Reloader list and put
`secret.reloader.stakater.com/reload: "<secret>"` on each Deployment's own
metadata (ADR-015), in this PR.

AGENTS.md: a listed namespace that does not exist fails the
`platform-reloader` sync, so each namespace must always exist when Reloader
runs. Checked in Terraform:
- `pocket-id`: `kubernetes_namespace_v1.pocket_id` is gated on
  `argocd_enabled`; Reloader is an Argo app, so it always exists. **Safe.**
- `coder`: created only when `coder_enabled`. **Not guaranteed.**
- `atuin`: created by Argo (`CreateNamespace=true`), no Terraform namespace.
  **Not guaranteed.**

Owner decision: the business namespaces must exist before Reloader lists them,
created as part of deploying the Argo platform itself. Split by who writes into
the namespace first:

- **`pocket-id` and `coder` stay in Terraform.** Terraform seeds Secrets and
  ConfigMaps there (`pocket-id-public`, `coder-oidc`, ...) before the `root`
  Application exists, so the namespace must predate Argo (existing AGENTS.md
  exception). `pocket-id` is already gated on `argocd_enabled` (Reloader is an
  Argo app, so it always exists). `coder` is gated on `coder_enabled` today;
  the gate becomes `argocd_enabled || coder_enabled`, **same resource address**,
  so state is unchanged and `terraform plan` shows 0 destroy / 0 replace.
- **`atuin` moves to Git**: new `argocd/bootstrap/namespaces.yaml` (listed in
  `argocd/bootstrap/kustomization.yaml`) with a `Namespace` for `atuin`. The
  `argocd/profiles/*` kustomizations already include `../../bootstrap`, so k3d
  and DR get it with no change. Annotations:
  - `argocd.argoproj.io/sync-wave: "-1"`: inside the single `root` Application
    it is created before the ApplicationSets (in-Application order, so it is
    enforced; cross-Application waves are not, ADR-006);
  - `argocd.argoproj.io/sync-options: Prune=false,Delete=false`: `root` has
    `prune: true`, and removing the manifest from Git would otherwise delete the
    namespace and everything in it.
  The `app-atuin` row sets `createNamespace: "false"`. No Terraform change and
  no `import {}`: Argo adopts the namespace it already created (no tracking
  label conflict to be proven on k3d, see risks).
- `root-app.yaml` itself is not changed (Terraform reads it as a single
  Application manifest via `yamldecode`; it cannot hold extra objects).
- The three namespaces (`atuin`, `coder`, `pocket-id`) go into the Reloader list
  and AGENTS.md's namespace notes (Terraform-owned: `coder`, `pocket-id`;
  Git-owned in `argocd/bootstrap/namespaces.yaml`: `atuin`). Every other
  namespace is untouched.
- Acceptance: on k3d, the `atuin` Namespace has the same UID before and after;
  `platform-reloader` syncs Healthy with all five namespaces; `terraform plan`
  shows no change to `kubernetes_namespace_v1.pocket_id`/`.coder` addresses.

### 5. Guard and docs

CI check (script): every `*.yaml.example` uses only the placeholder grammar, no
`argocd/**/*.example.yaml` exists. "No `*.enc.yaml` in the public copy" stays a
Phase 1 copy-time exclusion (ADR-034). Docs: contract table in
`docs/sops-age-secrets.md`; ADR-034 Phase 3 row/§4 updated (`.yaml.example`,
`secretsPath`, URI rule); `AGENTS.md` pointer.

### 6. User guide: "Create your own secrets"

A new section at the top of `docs/sops-age-secrets.md` (README links to it),
written for someone with a fresh clone. Steps, each with the exact command and
the expected result:

1. **Key.** `age-keygen -o ~/.config/sops/age/keys.txt`; where to keep it and
   back it up; never commit it. How the key reaches the cluster (Terraform
   seeds the operator's age Secret; ADR-005).
2. **Generate.** `just secrets-init` (optionally `AGE_RECIPIENT=...`); what it
   creates (14 `*.enc.yaml` next to the `*.yaml.example` templates), that it
   never overwrites, and that it prints no secret values.
3. **Fill in what cannot be generated.** The `@USER:` values (`SMTP_PASSWORD`),
   passed as env vars before running, or edited later with `sops`.
4. **Use an external database for one app.** `<APP>_DATABASE_URI=postgresql://...
   just secrets-init` (list of apps and env names), required URI shape
   (`sslmode`, URL-encoded password), Backstage needs `CREATEDB`, and that the
   in-cluster CNPG role/database stay unused.
5. **Change a secret later.** `sops argocd/apps/<app>/secrets/<file>.enc.yaml`;
   Reloader restarts the app; the password-continuity warning for CNPG roles
   (changing a role Secret without changing the live DB role breaks the app).
6. **Add your own secret.** Copy a `*.yaml.example`, use only the placeholder
   grammar, run `just secrets-init`; the check script rejects anything else.
7. **Safety.** `*.enc.yaml` stay out of the public repo; what to do if the
   private key leaks (rotate, re-run init on a new key, change DB passwords).

The per-app contract table (name, namespace, keys, source) sits below it.
"Done" for the guide: someone following only this page, on a throwaway key and
the k3d profile, reaches working Secrets without reading the script. The
builder runs the guide's commands verbatim during the live check.

## Verification (AGENTS.md live-verify rule)

- Unit: throwaway age key in a temp dir; all 14 outputs decrypt; second run
  changes nothing; shared password matches between role and URI; override
  honored; nothing secret on stdout; placeholder check passes/fails correctly.
- Live k3d (`just k3d-up`, `examples/complete/`): (a) fresh key + `secrets-init`
  on a tree without owner `*.enc.yaml` -> SopsSecrets materialize, apps start;
  (b) migration: from the current state, record Secret UIDs, merge, show same
  UIDs and Applications Synced/Healthy with the 5 secrets Apps gone;
  (c) Backstage with `POSTGRES_URL` reaches DB and creates plugin DBs;
  (d) override: point one app at a second Postgres via `<APP>_DATABASE_URI`;
  (e) Reloader (ADR-015): for one app, change its URI Secret (edit with `sops`,
  as in guide step 5), then show the pod restarted (new pod name/start time or
  `last-reloaded-from` change) and the app uses the new value. Run it on an
  app in `platform-apps` or `homepage` (the only namespaces Reloader watches)
  and on the Backstage Deployment's `backstage-env` annotation.
  Evidence in the PR. If Docker/k3d is unavailable, stop and say so.

## Verification environment (builder's call, constraints)

Argo reads Git, not the working tree, and `examples/complete/` seeds the age
private key from the owner-encrypted `secrets.enc.yaml`. Live checks therefore
run in a temporary copy (never the real tree), with a throwaway age key and
generated files served to the cluster from a local git mirror or throwaway
branch (AGENTS.md: private GitHub from inside the cluster needs a mirror).
No new `examples/` variables. Owner secrets are not used or printed beyond the
single OneTimeSecret value and the `backstage-env` edit described above.
Role `SopsSecret`s under `argocd/<app>/` stay in the `*-database` Applications
(unchanged scope); only the 5 app `*-secrets` Applications merge.

## Left to the builder

Script structure, placeholder parsing, template contents per app, test layout,
contract table wording, the PR/commit split.

## Your calls to check (mine, not agreed)

- `.yaml.example`, bash script, `.sops.yaml` only when absent, guard as CI check
  (not `.gitignore`).
- No resource sync-wave annotations on SopsSecrets (rely on pod retry); revisit
  if k3d shows a problem.
- Third source is the same code repo, not a consumer repo (Phase 5).
- Secrets now follow the app's `enabled` flag; there is no separate toggle.
- Backstage digest bump and `POSTGRES_PASSWORD` removal are a post-merge
  follow-up with both keys coexisting in between.
