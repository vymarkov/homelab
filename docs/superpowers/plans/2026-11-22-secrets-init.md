# secrets-init, URI-only DB connections, secrets inside the app Application — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A fresh clone plus the user's own age key produces a working secrets set with `just secrets-init`; every app's Postgres connection is one swappable URI; each app's secrets sync inside the app's own Argo Application.

**Architecture:** `*.yaml.example` SopsSecret templates with a closed placeholder grammar, rendered and encrypted by `scripts/secrets-init.sh`; a new optional `secretsPath` in `features.yaml` makes the ApplicationSet add a third (directory) source to helm apps; business namespaces are created before Reloader lists them (Terraform for `coder`/`pocket-id`, Git for `atuin`).

**Tech Stack:** bash, sops 3.11 / age 1.3 / openssl, yq-go 4, just, Argo CD ApplicationSet (go-template), kustomize, Terraform (module `terraform/`, wrapper `examples/complete/`), k3d.

**Spec:** `docs/superpowers/specs/2026-11-22-secrets-init-design.md` (read it first; section numbers below refer to it).

## Global Constraints

- Run every tool through `devbox run --` (AGENTS.md). Terraform only via `examples/complete/`.
- No new `variable` under `examples/` (AGENTS.md). No new file named `*.example.yaml` under `argocd/` (Argo would apply it); templates are `*.yaml.example`.
- Placeholder grammar is closed: `@GEN:password:<id>`, `@GEN:secret:<id>`, `@USER:<NAME>`.
- `secrets-init` never overwrites an existing `*.enc.yaml`, never prints a secret value, encrypts with explicit `sops -e --age <recipient> --encrypted-regex '^(data|stringData)$'`.
- Every DB connection is one `postgresql://` URI in one Secret key (AGENTS.md "Database connections"); the DB host/user/name appear nowhere else.
- Reloader annotations go on the workload object metadata, not the pod template (ADR-015); a listed Reloader namespace must always exist.
- Do not print, log or commit decrypted owner values. Decrypt only: the OneTimeSecret `AUTH_DATABASE_URL_MIGRATIONS` shape and the `backstage-env` edit.
- `helm/charts/**` is not touched (no chart version bump needed).
- Argo adoption failure or any live Secret deleted/recreated: **stop and ask the owner** (spec 4).
- Live k3d proof is required before calling this done (AGENTS.md); if Docker/k3d is unavailable, stop and say so.
- Conventional Commits; branch `feat/119-secrets-init`; scope `(#119)` in subjects.

## Review Focus

1. A target `*.enc.yaml` already exists → skipped, bytes unchanged (Task 3 test).
2. `<APP>_DATABASE_URI` containing `@`, `&`, `$`, `%`, quotes → written verbatim, no shell/sed expansion (Task 3 test).
3. No `AGE_RECIPIENT` and no `~/.config/sops/age/keys.txt` → clear error, non-zero, nothing written (Task 3 test).
4. A template with an unknown placeholder or a literal `CHANGE_ME`-style value → rejected by the check (Task 1 test).
5. A features row whose `secretsPath` directory does not exist, or a helm row without `secretsPath` → exactly the old render (Task 5 tests).

---

### Task 1: Placeholder grammar check and its CI wiring

**Files:**
- Create: `scripts/check-secret-templates.sh`, `scripts/test-check-secret-templates.sh`
- Create: `.github/workflows/secrets-checks.yaml`

**Interfaces:**
- Produces: `check-secret-templates.sh [ROOT]` exits 0 when every `argocd/**/*.yaml.example` parses as YAML, is `kind: SopsSecret`, uses only the closed placeholder grammar in `stringData` values (empty string allowed), and no `argocd/**/*.example.yaml` exists; exits 1 with `check-secret-templates: <file>: <reason>` on stderr otherwise.

- [ ] **Step 1:** Write `test-check-secret-templates.sh` following the fixture style of `scripts/test-check-fork-safe-workflows.sh` (`run_case name want-exit content`, temp root). Cases: valid template (0); unknown `@GEN:foo:x` (1); literal `changeme` value (1); non-SopsSecret kind (1); unparseable YAML (1); stray `argocd/x/foo.example.yaml` (1); empty `stringData` value (0).
- [ ] **Step 2:** Run `devbox run -- bash scripts/test-check-secret-templates.sh`. Expected: FAIL (script missing).
- [ ] **Step 3:** Implement `check-secret-templates.sh` (bash + `yq -o=json`, same shape as `check-fork-safe-workflows.sh`; parse before checking, a YAML error must fail).
- [ ] **Step 4:** Re-run the test. Expected: every case `ok:`.
- [ ] **Step 5:** Add `.github/workflows/secrets-checks.yaml`: `on: pull_request` + push to master, `runs-on: ubuntu-latest` (fork-safe: no owner literal, no self-hosted label), steps run both scripts. Run `bash scripts/check-fork-safe-workflows.sh` → exit 0.
- [ ] **Step 6:** Commit `ci: check secret templates and placeholder grammar (#119)`.

### Task 2: The 14 templates

**Files:**
- Create (next to each existing `*.enc.yaml`, same directory): `sopssecret-<same-name>.yaml.example` for the 14 files listed by `git ls-files 'argocd/**/*.enc.yaml'`.

**Interfaces:**
- Consumes: Task 1 grammar.
- Produces: per template, the `metadata.name/namespace`, annotations, `type`/`labels` and `stringData` keys identical to the owner file (keys listed in spec 3 and by `awk` over each `*.enc.yaml`), values replaced by placeholders. Shared ids: `pocketid`, `atuin`, `coder`, `backstage`, `onetimesecret`, `app`, `superuser`.

- [ ] **Step 1:** For each owner file read the non-secret structure (`sed -E 's/ENC\[[^]]*\]/ENC[…]/g'`) and the role/user names from `argocd/platform/cnpg-cluster/values.yaml`.
- [ ] **Step 2:** Pocket ID, Atuin, Coder, OneTimeSecret, Backstage URI keys: `postgresql://<role>:@GEN:password:<id>@postgresql-rw.postgresql.svc.cluster.local:5432/<db>?sslmode=…&connect_timeout=…`. Take the exact params from the owner's decrypted value into a **temp file outside the repo**, compare only the part after `@`, delete the temp file (Global Constraints). Do the same once for `AUTH_DATABASE_URL_MIGRATIONS` (user may differ).
- [ ] **Step 3:** Role Secrets, `postgresql-app`, `postgresql-superuser`: `username` literal, `password: @GEN:password:<id>`. `homepage-auth`, `pocket-id-encryption`, `AUTH_SESSION_SECRET`, OneTimeSecret `SECRET`/`AUTH_SECRET`/`ARGON2_SECRET`/`ACCOUNT_ID_SECRET`/`VALKEY_PASSWORD`/`valkey.conf`: `@GEN:secret:<id>`; `VALKEY_URL` embeds the valkey password id; `SMTP_PASSWORD: "@USER:SMTP_PASSWORD"`; `SECRET_PREVIOUS: ""`.
- [ ] **Step 4:** Backstage template carries both `POSTGRES_URL` and `POSTGRES_PASSWORD` (same id `backstage`), with a comment that the password key is dropped after the image bump (spec 3).
- [ ] **Step 5:** Run `devbox run -- bash scripts/check-secret-templates.sh` → exit 0; `git ls-files -o --exclude-standard argocd | grep -c 'yaml.example$'` → 14.
- [ ] **Step 6:** Commit `feat(secrets): add yaml.example templates for all SopsSecrets (#119)`.

### Task 3: `just secrets-init`

**Files:**
- Create: `scripts/secrets-init.sh`, `scripts/test-secrets-init.sh`
- Modify: `justfile` (add recipe `secrets-init` calling `bash scripts/secrets-init.sh`; keep the file's `require()` style, add nothing else)

**Interfaces:**
- Consumes: templates from Task 2, grammar from Task 1.
- Produces: `secrets-init.sh [ROOT]`. Env: `AGE_RECIPIENT`, `<APP>_DATABASE_URI` (`ATUIN`, `POCKETID`, `CODER`, `BACKSTAGE`, `ONETIMESECRET`), `ONETIMESECRET_DATABASE_URI_MIGRATIONS`, `SMTP_PASSWORD`. Exit 0 on success; non-zero on missing recipient/tool or a required `@USER` unset. Stdout lists only file names plus `created N, skipped M`.

- [ ] **Step 1:** Write `test-secrets-init.sh` (temp root copy of `argocd/**/*.yaml.example` + generated `age-keygen` key; never touches the real tree). Cases, each asserting exit code and output: (a) all 14 `*.enc.yaml` created and `sops -d` with the throwaway key succeeds; (b) second run: `created 0, skipped 14`, files byte-identical; (c) pocket-id role password equals the password inside `DB_CONNECTION_STRING` after decrypt; (d) `ATUIN_DATABASE_URI='postgresql://u:p@a&b$c%40@h:5432/d?x=1&y=2'` written verbatim and the atuin role Secret still created; (e) no `AGE_RECIPIENT` and no keys file → non-zero, zero files written; (f) stdout never contains any decrypted value; (g) existing `.sops.yaml` naming another recipient → warning, file unchanged, output still encrypted to the chosen recipient; (h) `SMTP_PASSWORD` unset → empty string, exit 0.
- [ ] **Step 2:** Run it. Expected: FAIL.
- [ ] **Step 3:** Implement per spec 2 (recipient from `AGE_RECIPIENT` else `age-keygen -y ~/.config/sops/age/keys.txt`; passwords `openssl rand -hex 24` (URL-safe); tokens from `openssl rand`, matching the length/charset of the corresponding owner value (check length only); placeholder substitution with bash parameter expansion, **not** sed/envsubst, so override values are never interpreted; create `.sops.yaml` only if absent).
- [ ] **Step 4:** Run the test → every case `ok:`. Then `devbox run -- just secrets-init` in a temp copy with a throwaway key → exit 0.
- [ ] **Step 5:** Commit `feat(secrets): add just secrets-init (#119)`.

### Task 4: Backstage connects through `POSTGRES_URL`

**Files:**
- Modify: `backstage/app-config.production.yaml` (header comment + `backend.database.connection: ${POSTGRES_URL}`; keep `client: pg`, `knexConfig`)
- Modify (owner secret): `argocd/apps/backstage/secrets/sopssecret-backstage.enc.yaml` — **add** `POSTGRES_URL`, keep `POSTGRES_PASSWORD`

**Interfaces:**
- Consumes: Task 2 Backstage template (key names).
- Produces: a Backstage image built from this change; owner secret with both keys (no outage with the old image).

- [ ] **Step 1:** Edit the app-config; grep that no host/port/user remain: `grep -nE 'host:|user:|password:' backstage/app-config.production.yaml` shows none under `backend.database`.
- [ ] **Step 2:** `devbox run -- sops` edit of the owner file adding `POSTGRES_URL` = `postgresql://backstage:<existing password, urlencoded>@postgresql-rw.postgresql.svc.cluster.local:5432` (no database path; each plugin keeps `backstage_plugin_<id>`). Do not print values. Verify with `sops -d … | yq 'keys'` (keys only).
- [ ] **Step 3:** Check `backstage/README.md` / docs mention of `POSTGRES_PASSWORD` (`grep -rn POSTGRES_PASSWORD docs backstage`) and update to `POSTGRES_URL`.
- [ ] **Step 4:** Commit `feat(backstage): connect to Postgres through POSTGRES_URL (#119)`. (Digest bump and dropping `POSTGRES_PASSWORD` are the post-merge follow-up, Task 9.)

### Task 5: `secretsPath` third source and removing the five `*-secrets` Applications

**Files:**
- Modify: `argocd/bootstrap/applicationset.yaml` (helm branch: append a source `{repoURL: .values.codeRepoUrl, targetRevision: .values.codeRevision, path: .secretsPath}` when the row sets `secretsPath`; add `secretsPath` to the header comment list)
- Modify: `argocd/config/features.yaml`, `features.prod.yaml`, `features.k3d.yaml`, `disaster-recovery-test.yaml`
- Modify: `scripts/check-backstage.sh:65`, `docs/coder-platform.md:93`, `docs/oidc-pocket-id.md:51`
- Create: `scripts/check-secrets-path.sh`, extend the render test pattern of `scripts/check-homepage-appset.sh` / `scripts/homepage-appset-render`

**Interfaces:**
- Produces: row key `secretsPath` (string, repo-relative dir). Rows: `app-atuin` → `argocd/apps/atuin/secrets`, `platform-pocket-id` → `argocd/apps/pocket-id/secrets`, `platform-coder` → `argocd/apps/coder/secrets`, `app-backstage` → `argocd/apps/backstage/secrets`, `app-onetimesecret` → `argocd/apps/onetimesecret/secrets`. `check-secrets-path.sh` exits 1 if any `secretsPath` directory is missing.

- [ ] **Step 1:** Write failing render tests using the existing render helper: (a) a helm row with `secretsPath` renders three sources, the third with that path; (b) a helm row without it renders exactly the current two sources (diff vs. current output for every existing helm row = empty); (c) `check-secrets-path.sh` on a row pointing to a missing dir exits 1.
- [ ] **Step 2:** Run → FAIL.
- [ ] **Step 3:** Implement the template change (inside the existing `templatePatch`, `hasKey . "secretsPath"` guard like the other optional keys) and `check-secrets-path.sh`.
- [ ] **Step 4:** Move the five secrets into the app rows; delete the five `*-secrets` rows from the base and overlays (OneTimeSecret enablement now follows `app-onetimesecret`). Update `check-backstage.sh` to assert the `secretsPath` instead of the removed Application, and the two docs.
- [ ] **Step 5:** Run the render tests, `scripts/check-features-overlays.sh`, `scripts/check-backstage.sh`, `scripts/check-secrets-path.sh`, `kubectl kustomize argocd/profiles/k3d` (renders) → all pass.
- [ ] **Step 6:** Commit `feat(argocd): sync app secrets inside the app Application via secretsPath (#119)`.

### Task 6: Namespaces exist before Reloader; Reloader covers the three apps

**Files:**
- Create: `argocd/bootstrap/namespaces.yaml` (`Namespace atuin`; annotations `argocd.argoproj.io/sync-wave: "-1"`, `argocd.argoproj.io/sync-options: Prune=false,Delete=false`); modify `argocd/bootstrap/kustomization.yaml`
- Modify: `argocd/config/features.yaml` (`app-atuin`: `createNamespace: "false"`)
- Modify: `terraform/coder.tf:17-18` (`count = var.argocd_enabled || var.coder_enabled ? 1 : 0`, same resource address)
- Modify: `argocd/platform/reloader/values.yaml` (`namespaces: ["homepage", "platform-apps", "atuin", "coder", "pocket-id"]`)
- Modify: `argocd/apps/atuin/values.yaml`, `argocd/apps/pocket-id/values.yaml`, `argocd/apps/coder/values.yaml` (Reloader annotation on the workload metadata: `secret.reloader.stakater.com/reload` = `atuin-db` / `pocket-id-db,pocket-id-encryption` / `coder-db-url` plus any other Secret the workload already reads; chart knob differs per chart, check each)
- Modify: `AGENTS.md` (namespace exceptions: `atuin` Git-owned in `argocd/bootstrap/namespaces.yaml`, `coder`/`pocket-id` Terraform-owned under `argocd_enabled`)

**Interfaces:**
- Produces: five namespaces guaranteed present when `platform-reloader` syncs.

- [ ] **Step 1:** Failing check first: extend `scripts/check-features-overlays.sh` (or add `scripts/check-reloader-namespaces.sh`) so every namespace in `reloader.namespaces` other than `homepage`/`platform-apps` is declared in `argocd/bootstrap/namespaces.yaml` or in a Terraform `kubernetes_namespace_v1` gated on `argocd_enabled`; run → FAIL for the current list once edited.
- [ ] **Step 2:** Make the edits above; re-run → pass.
- [ ] **Step 3:** `devbox run -- terraform -chdir=terraform init -backend=false` then `devbox run -- terraform -chdir=terraform validate` → "Success". The 0 destroy / 0 replace check for `kubernetes_namespace_v1.coder` and `.pocket_id` runs in Task 8 step 8.
- [ ] **Step 4:** Commit `feat(argocd): create business namespaces before Reloader and wire Reloader for atuin, coder, pocket-id (#119)`.

### Task 7: Docs and ADR

**Files:**
- Modify: `docs/sops-age-secrets.md` (new top section "Create your own secrets", 7 steps from spec 6; per-app contract table: name, namespace, keys, source, `CREATEDB` note for Backstage)
- Modify: `docs/decisions/ADR-034-public-homelab-repo.md` (Phase 3 row and §4: `.yaml.example`, `secretsPath`, URI rule, `secrets-init` env overrides)
- Modify: `README.md` (link to the guide), `AGENTS.md` (one-line pointer; the DB-URI rule is already there), `TODO.md` if it lists this item, `CHANGELOG.md` only if the repo's release flow expects manual edits (check ADR-032 first)

- [ ] **Step 1:** Write the guide with exact commands; every command block is later executed verbatim (Task 8).
- [ ] **Step 2:** `devbox run -- bash scripts/check-secret-templates.sh` and any docs-lint the repo has (`grep -rn "docs" .github/workflows | head`) pass.
- [ ] **Step 3:** Commit `docs(secrets): guide for creating your own secrets, ADR-034 update (#119)`.

### Task 8: Live k3d verification (spec "Verification"), then PR

**Files:** none committed except the PR body (evidence: commands + outcomes, no secrets).

- [ ] **Step 1:** Unit scripts from Tasks 1, 3, 5 all green; `scripts/check-fork-safe-workflows.sh` green.
- [ ] **Step 2:** Temp copy + throwaway key + local git mirror (Global Constraints, spec "Verification environment"); `just k3d-up` → `eval "$(just k3d-env)"` → `kubectl get nodes` Ready. If Docker/k3d is unavailable: stop and say so.
- [ ] **Step 3 (a):** From the guide only: generate key, `just secrets-init`, `terraform -chdir=examples/complete apply`; show SopsSecrets → Secrets materialize and the five apps Ready.
- [ ] **Step 4 (b):** Migration on the pre-change state: record `kubectl get secret -o jsonpath` UIDs and the `atuin` Namespace UID, apply the branch, show same UIDs, five `*-secrets` Applications gone, all apps `Synced/Healthy`. If adoption fails or any Secret/Namespace would be recreated: **stop and ask the owner**.
- [ ] **Step 5 (c):** Backstage reaches Postgres with `POSTGRES_URL` and `backstage_plugin_*` databases exist.
- [ ] **Step 6 (d):** Second Postgres in k3d; run the guide's step 4 for one app; app serves against it.
- [ ] **Step 7 (e):** Reloader: edit one app's URI Secret with `sops`, show the pod restart and new value, for one `platform-apps` app and for `atuin` or `pocket-id` (newly covered).
- [ ] **Step 8:** `terraform -chdir=examples/complete plan` → no destroy/replace; `platform-reloader` Healthy with five namespaces.
- [ ] **Step 9:** Push the branch, open the PR with the evidence; confirm CI green (`gh run list --branch feat/119-secrets-init`). Do not merge without the owner.

### Task 9: Post-merge follow-up (separate commit/PR, after the new Backstage image is published)

- [ ] **Step 1:** Take `tag`/`digest` from the master-push image workflow and bump `argocd/apps/backstage/values.yaml` (`image.tag`, `image.digest`).
- [ ] **Step 2:** After Backstage is Healthy on the new image, drop `POSTGRES_PASSWORD` from the owner `backstage-env` (with `sops`) and from the Backstage template; commit `fix(backstage): drop POSTGRES_PASSWORD after image bump (#119)`.
