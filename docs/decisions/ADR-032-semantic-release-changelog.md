# ADR-032: semantic-release for GitHub Releases and CHANGELOG.md

- Status: Accepted (2026-11-09). Implement PRs not landed.
- Date: 2026-11-09 (re-eval same day; owner decision locked automatic
  semantic-release, `v0.1.0`, both linters, in-tree CHANGELOG)
- Deciders: repository owner
- Related:
  - [issue #92](https://github.com/vymarkov/k8s-homelab/issues/92)
  - [ADR-027](ADR-027-github-self-hosted-runners.md) (self-hosted runners; which jobs stay GitHub-hosted)
  - Helm chart version CI: `.github/workflows/helm-charts.yaml`

Refs #92

## Recommendation (accepted)

1. **Do not adopt Changesets or release-please.**
2. **Releases are automatic** via **semantic-release** on **push to `master`**
   (GitHub Release + git tag). Not manual GitHub auto-generated notes.
3. **Versioning starts at `v0.1.0`.** The owner **seeds** git tag `v0.1.0` on a
   chosen commit **before** the first release job runs. Config does **not**
   invent `0.1.0` (unseeded first release is hard-coded `1.0.0`). Stay on
   `0.x` by mapping **breaking → minor** until that rule is removed for
   `1.0.0`.
4. **Enforce both** Conventional **PR-title** lint
   (`amannn/action-semantic-pull-request`) **and** **commitlint** on commits.
   No path filters (docs-only PRs too). Become **required checks** when
   GitHub allows (today: private user repo, protection/rulesets API **403**).
5. **Keep `CHANGELOG.md` in git** from the start:
   `@semantic-release/changelog` + `@semantic-release/git`. Catches below.
6. **Helm `Chart.yaml` stays independent** (existing bump CI). Repo tags are
   not chart versions.
7. **This ADR is docs only.** Workflows land in follow-up PRs (Implementation
   plan).

## Context

Issue #92 asked whether to adopt
[Changesets](https://changesets.dev/guide/automating). Research compared
Changesets, release-please, semantic-release, git-cliff, and GitHub native
notes. Owner decision then locked: automatic semantic-release, start at
`v0.1.0`, both linters, in-tree CHANGELOG.

`master` still ends at **ADR-030**. Open [PR #90](https://github.com/vymarkov/k8s-homelab/pull/90)
uses **ADR-031**, so this record is **ADR-032**.

Facts (2026-11-09, `origin/master`
`20b527c3c8fb3651d6f53aac550e456e745eede6`):

- **F1.** Terraform/Helm/Argo CD repo. No root `package.json`, no tags, no
  Releases, no `CHANGELOG.md`. `backstage/` has its own packages.
- **F2.** Conventional Commits on commits/branches/PR titles. No commitlint
  or PR-title action today.
- **F3.** Merge-only (`squashMergeAllowed: false`). GitHub merge subject
  `Merge pull request #N from …`; PR title in the body.
- **F4.** Helm charts versioned in-chart (`helm-charts.yaml`).
- **F5.** ADR-027: helm/homepage stay `ubuntu-latest`. DinD jobs use
  `gha-runners`. Branch **protection** and **rulesets** APIs return
  **403** (`Upgrade to GitHub Pro or make this repository public`). Repo is
  **private**, user-owned. **No readable required checks or rulesets.**
  `GITHUB_TOKEN` can push to `master` **today**; that changes if rulesets
  or protection are enabled later.
- **F8.** Last 200 non-merge commits: **99.5%** Conventional; **41.5%**
  `feat`/`fix`. Last 40 PR titles: **87.5%** Conventional.
- **F9.** semantic-release range is `lastTag..HEAD` including merges
  ([get-commits.js](https://github.com/semantic-release/semantic-release/blob/master/lib/get-commits.js),
  [git.js](https://github.com/semantic-release/semantic-release/blob/master/lib/git.js)).
  Default parser has **no `mergePattern`**. GitHub merge **subjects** do
  not match `type: subject` → **no bump**. Branch `feat`/`fix` **do**.
  Do **not** add a GitHub `mergePattern` (duplicate risk).
- **F10.** With **no** last release, next version is **`FIRST_RELEASE` =
  `1.0.0`**
  ([constants.js](https://github.com/semantic-release/semantic-release/blob/master/lib/definitions/constants.js),
  [get-next-version.js](https://github.com/semantic-release/semantic-release/blob/master/lib/get-next-version.js)).
  FAQ: starting at `0.0.1` is **unsupported**. Seeding **`v0.1.0`** makes
  `lastRelease.version = 0.1.0`; then `semver.inc('0.1.0', type)`:
  patch → `0.1.1`, minor → `0.2.0`, **major → `1.0.0`**.
- **F15.** Default analyzer: breaking (`BREAKING CHANGE:` footer or `!`
  with **conventionalcommits** preset) → **major**
  ([default-release-rules.js](https://github.com/semantic-release/commit-analyzer/blob/master/lib/default-release-rules.js),
  FAQ “Commit with breaking change → Major”). Angular default
  `headerPattern` does **not** treat `feat!:` as type `feat` (the `!`
  breaks the `type:` parse). Use **`preset: "conventionalcommits"`** so
  `feat!:` is breaking, then cap it (Decision 3).
- **F16.** [FAQ](https://semantic-release.org/support/faq/) and
  [@semantic-release/git](https://github.com/semantic-release/git)
  **advise against** committing during release (protection bypass,
  hooks). Owner decision is to keep `CHANGELOG.md` in git; we accept that
  complexity (Decision 5).
- **F17.** commitlint **`defaultIgnores: true`** skips `Merge pull
  request`, `Merge branch`, Revert, semver tags
  ([configuration](https://commitlint.js.org/reference/configuration.html)).
  Keep that. Range for PRs:
  `--from ${{ github.event.pull_request.base.sha }} --to ${{ github.event.pull_request.head.sha }}`
  ([CI setup](https://commitlint.js.org/guides/ci-setup.html)).

## Decision

1. **Tool:** semantic-release on **`push` to `master`**. Plugins (order):
   `@semantic-release/commit-analyzer`,
   `@semantic-release/release-notes-generator`,
   `@semantic-release/changelog`,
   `@semantic-release/git`,
   `@semantic-release/github`.
   **No** `@semantic-release/npm`. `branches: ['master']`.
   `tagFormat: 'v${version}'` (default).
2. **Preset:** `conventionalcommits` on analyzer + notes generator (and
   the same parser for commitlint) so `feat!:` / `BREAKING CHANGE:` parse.
3. **Start at `v0.1.0` (two pieces):**
   - **Seed tag (the owner, not the workflow):** `git tag v0.1.0 <chosen
     sha>` and `git push origin v0.1.0` on the commit that is the
     **baseline** (recommended: `master` **after** PR B merges, **before**
     any later `feat`/`fix` push; or current `master` **before** PR B if
     B’s commits must not appear in `0.1.1`/`0.2.0` notes). **PR B
     commits must be `ci` / `chore` / `docs` only** so they do not bump
     once the tag exists. Without this tag, the first run publishes
     **`v1.0.0`** and dumps all history into notes.
   - **Stay on `0.x`:** `.releaserc` `releaseRules`:
     `{ breaking: true, release: "minor" }` **first** in the list
     ([commit-analyzer](https://github.com/semantic-release/commit-analyzer):
     custom rules take precedence; default `{ breaking: true, release:
     "major" }` would otherwise `semver.inc(0.1.0, 'major')` → **1.0.0**).
     Then `feat` → minor (`0.y+1.0`), `fix`/`perf` → patch.
   - **Tradeoff:** the breaking→minor rule is **unconditional**. It will
     still demote breaking changes after `1.0.0` unless **removed** (and
     a breaking commit, or a manual `v1.0.0` tag, used to leave `0.x`).
     That removal is a **follow-up** when leaving 0.x for 1.0. Document in
     `.releaserc` comment.
4. **Lint (required checks, no path filters), `ubuntu-latest`:**
   - PR titles: `amannn/action-semantic-pull-request` on
     `pull_request` `opened`/`edited`/`synchronize`/`reopened`.
   - Commits: commitlint `@commitlint/config-conventional`,
     `defaultIgnores: true` (GitHub merge commits ignored). `fetch-depth:
     0`. Authors still write Conventional Commits on **every non-merge
     commit**; PR title **and** commits both gate merge.
5. **CHANGELOG.md** via changelog + git plugins. Default git message
   `chore(release): ${nextRelease.version} [skip ci]`
   ([@semantic-release/git](https://github.com/semantic-release/git)).
   Keep `[skip ci]` so the release commit does **not** re-run workflows
   (loop). `chore` does not bump. commitlint must **allow** that message
   (conventional `chore` + subject; do not forbid `[skip ci]`).
6. **Node install:** **minimal private root `package.json` +
   `package-lock.json`** (`private: true`). Pins `semantic-release`,
   `@semantic-release/{changelog,git,github}` (github is a
   semantic-release dependency; still list what we configure),
   `conventional-changelog-conventionalcommits`, `@commitlint/cli`,
   `@commitlint/config-conventional`. CI: `npm ci` then
   `npx semantic-release` / `npx commitlint` (local bins). **Not** a
   long unpinned `npx -p a -p b` line. Not an app to publish.
7. **Runner / tokens:** `runs-on: ubuntu-latest` (ADR-027: no Docker).
   **Not** `gha-runners`. Job permissions:
   `contents: write`, `issues: write`, `pull-requests: write`
   ([@semantic-release/github](https://github.com/semantic-release/github)).
   `fetch-depth: 0`. Checkout `persist-credentials: true` so git can
   push.
8. **Git push identity / protection (catch):**
   - **Today (F5): no readable protection/rulesets → `GITHUB_TOKEN` is
     enough** for `@semantic-release/git` to commit `CHANGELOG.md` to
     `master` and for the github plugin to tag + Release.
   - **When rulesets or required PR reviews/checks are enabled:**
     `GITHUB_TOKEN` **cannot** bypass
     ([GHA recipe](https://semantic-release.org/recipes/ci-configurations/github-actions)).
     Then: **GitHub App** installation token (`actions/create-github-app-token`)
     + ruleset **bypass** for that App (documented preference over a
     PAT). Deploy key can push git but **cannot** call the Releases API
     — would still need `GITHUB_TOKEN`/`App` for `@semantic-release/github`.
     Do not use a long-lived PAT unless that tradeoff is accepted.
   - Author of the changelog commit: semantic-release-bot
     (`COMMIT_NAME` / `COMMIT_EMAIL` in
     [constants.js](https://github.com/semantic-release/semantic-release/blob/master/lib/definitions/constants.js))
     unless `GIT_AUTHOR_*` is set.
9. **Helm:** unchanged independent `Chart.yaml`.
10. **Dry-run:** optional `pull_request` job `npx semantic-release --dry-run`
    (no path filter). Does not publish.

### Author / agent duties

- Conventional **PR title** (required check).
- Conventional **every non-merge commit** (required check). Merge
  commits GitHub generates are ignored by commitlint.
- No changeset files.
- Chart PRs still bump `Chart.yaml`.
- Do not put `feat`/`fix` in the semantic-release **implement** PR if
  `v0.1.0` is already tagged (use `ci`/`chore`/`docs`).
- Breaking on `0.x` is a **minor** until the `releaseRules` cap is
  removed.

## Alternatives considered

Unchanged from the re-eval: Changesets and release-please rejected;
GitHub native notes rejected **as v1** after the owner decision; git-cliff
unnecessary if changelog plugin writes `CHANGELOG.md`.

## Consequences

- Every `feat`/`fix`/`perf`/breaking on `master` produces a tag,
  GitHub Release, and `CHANGELOG.md` commit.
- First automation is only safe **after** the owner’s `v0.1.0` tag.
- In-tree CHANGELOG requires a bot push to `master`; fine **until**
  protection exists, then an App + bypass is mandatory.
- `[skip ci]` on release commits means those pushes do **not** run
  required checks — they never go through a PR.

## Tokens / runners

| Need | Token | Why |
| --- | --- | --- |
| Tag + GitHub Release + CHANGELOG commit (today) | Job `GITHUB_TOKEN` `contents: write` + `issues`/`pull-requests: write` | No protection/rulesets readable |
| Same after rulesets | GitHub App + bypass; Releases API cannot use a deploy key alone | `GITHUB_TOKEN` cannot skip required reviews |
| Lint jobs | `contents: read` | checkout only |

## Implementation plan (follow-up PRs — not this ADR)

This PR stays **docs only**. Implement in **two** PRs, Conventional
Commits branch **and** title, both containing `ADR-032`. Merge method
unchanged (merge commit). **Do not merge this ADR until the owner is
ready;** implement PRs may stack after it.

### PR A — linters (can land first)

- Branch: `ci/adr-032-conventional-commits-lint`
- Title: `ci(release): ADR-032 require Conventional Commits on PRs and commits`
- Files (indicative): `commitlint.config.mjs` (`extends:
  '@commitlint/config-conventional'`, `defaultIgnores: true`); minimal
  `package.json` / lockfile with commitlint deps; workflow
  `.github/workflows/conventional-commits.yaml`:
  - `pull_request` (no `paths:`): PR-title action + commitlint from
    base SHA to head SHA, `fetch-depth: 0`, `ubuntu-latest`
  - `push` optional last-commit lint
- Make both jobs **required** when GitHub allows (F5: may be impossible
  until Pro/public). Until then they still run and fail the PR status.

### PR B — semantic-release (after A, after this ADR)

- Branch: `feat/adr-032-semantic-release`
- Title: `ci(release): ADR-032 semantic-release CHANGELOG and GitHub Releases`
  (use **`ci`/`chore`/`docs`**, not `feat`/`fix`, so a seed tag is not
  immediately followed by `0.2.0` from this PR).
- Files: `.releaserc.json` (Decision 1–3, plugin order, breaking→minor
  comment “remove at 1.0”); empty or heading-only `CHANGELOG.md` seed;
  extend `package.json` with semantic-release + changelog + git +
  conventionalcommits preset; workflow `.github/workflows/release.yaml`:
  `on.push.branches: [master]` (+ optional `workflow_dispatch` /
  dry-run on PRs), `ubuntu-latest`, permissions in Decision 7,
  `npm ci && npx semantic-release`.
- **The owner (not the agent):** after PR B is merged (or on the
  chosen SHA), create and push **`v0.1.0`** **before** the next
  releasable commit hits `master`. Confirm `git tag -l 'v0.*'` and that
  the release workflow’s first real run is `0.1.1` or `0.2.0`, not
  `1.0.0`.

### Later

- Remove breaking→minor when leaving `0.x`.
- If rulesets appear: GitHub App for the release job (Decision 8).

## Remaining implementation choices

1. Exact SHA for `v0.1.0` (current `master` vs merge of PR B).
2. When to drop breaking→minor (`1.0.0`).
3. GitHub App now vs wait until rulesets exist (today `GITHUB_TOKEN` is
   enough).

## Out of scope (this docs PR)

- Any `.github/workflows/*` or `package.json` in **this** PR.
- npm publish, Backstage versions, chart OCI, squash merges.
