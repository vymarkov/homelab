---
name: committing-and-pushing
description: Use when committing or pushing in k8s-homelab — writing a commit subject or PR title, deciding whether a commit gets `[skip ci]` (docs-only changes do, including the head), pushing work in progress, opening a PR, marking it ready or asking for review; or when a PR's required checks stay pending ("Expected — Waiting for status") or never ran.
---

# Committing and pushing

## Overview

CI minutes are spent only on commits someone will look at. A change that
touches more than docs goes to review on a head commit whose CI ran and
passed. A docs-only change carries `[skip ci]` by default, head included
(owner rule).

## One task, one PR

A task is one PR (owner rule), even when an ADR or a plan lists several
tickets. Put the order (Terraform before the Argo row, database before the
workload) into commits, and test the whole branch on the sandbox. Give a part
that changes prod its own heading in the PR body so it can be reviewed on its
own. Split into several PRs only when the owner asks.

## Commit subject and PR title

`type(scope): description`, Conventional Commits (ADR-032,
`commitlint.config.mjs`). The whole header stays within **100 characters**,
including a ` [skip ci]` suffix. The PR title follows the same form
(`conventional-commits.yaml` lints it). Commit bodies: optional
`commit-message-storyteller` skill.

## `[skip ci]`, per commit

| Commit | Subject ends with ` [skip ci]` |
|---|---|
| The whole PR diff is docs-only (next section) — every commit, **head included** | yes, by default |
| Work in progress, intermediate steps, notes you will not look at the CI of | yes |
| The head commit of a PR that changes anything beyond docs-only | **no, never** |
| Not sure it is docs-only | no |

GitHub skips a whole push when a commit in it carries the marker, and a PR's
checks when its head commit does. It reads the whole commit message, body
included: a body that merely mentions the marker skips CI too. Write the
marker only as the subject suffix, and never quote it in a body.

## Docs-only

Docs-only means every file in the PR diff against `origin/master` is one of:

- `docs/**/*.md` (runbooks, ADRs in `docs/decisions/`, `docs/agents/`, plans)
- `TODO.md`, `AGENTS.md`, `CLAUDE.md`, `.github/copilot-instructions.md`
- `.agents/skills/*/SKILL.md`
- `.agents/*.md` (canonical agent defs such as `coder.md`)
- `.claude/agents/**`, `.cursor/agents/**`, `.opencode/agents/**`, `.codex/agents/**`
  (tool discovery symlinks / thin wrappers for those agents)

and none of these, which a check reads or a path filter watches:

- `docs/runbooks/verdaccio*` — `helm-charts.yaml` path filter and
  `scripts/check-verdaccio.sh` assertions
- `docs/oidc-pocket-id.md` — `scripts/check-homepage-tf.sh` greps it

Everything else is not docs-only: code, scripts, configs, `values.yaml`,
charts, Terraform, workflows, secret templates, Markdown under `argocd/`,
`helm/`, `terraform/`, `examples/`, `backstage/`, `images/`, `.devcontainer/`.
One such file anywhere in the PR and the whole PR is not docs-only.

Check before the first marker, and again before the final push:

```bash
{ git diff --name-only origin/master...HEAD \
    | grep -vE '^(docs/.+\.md|TODO\.md|AGENTS\.md|CLAUDE\.md|\.github/copilot-instructions\.md|\.agents/skills/[^/]+/SKILL\.md|\.agents/[^/]+\.md|\.claude/agents/.+|\.cursor/agents/.+|\.opencode/agents/.+|\.codex/agents/.+)$'
  git diff --name-only origin/master...HEAD \
    | grep -E '^docs/(runbooks/verdaccio|oidc-pocket-id\.md$)'
} # any output: not docs-only
```

The marker also skips the checks that have no path filter: PR title lint,
commitlint, `secrets-checks`, and the Terraform module guard (which greps
every Markdown file outside `docs/decisions/` and `docs/superpowers/` for
init, plan or apply run directly in `terraform/`). Nothing runs them for you,
so run them locally (step 1 below).

## Before you ask for review or mark a PR ready

**Docs-only PR** (head carries `[skip ci]`):

1. Run the checks the marker skips, through mise:
   ```bash
   mise exec -- npx commitlint --from origin/master --to HEAD
   echo "<PR title>" | mise exec -- npx commitlint
   mise exec -- bash scripts/check-terraform-module.sh
   ```
2. Push, open the PR (`gh pr create --base master`), mark it ready. No CI to
   wait for.

**Any other PR** (head has no marker):

1. Run the local equivalents, through mise:
   ```bash
   mise exec -- npx commitlint --from origin/master --to HEAD
   for s in check-homepage-appset check-homepage-tf check-homepage-manifests check-gha-runners \
            check-argocd-code-repo check-argocd-overlay-tf check-backstage; do
     mise exec -- bash "scripts/$s.sh" >/dev/null && echo "ok $s" || echo "FAIL $s"; done
   mise exec -- bash scripts/check-features-overlays.sh --against origin/master
   ```
   App or platform change: the `testing-app-changes` skill runs the full set.
2. Make the head a normal commit and push it **on its own** (after any
   skipped commits are already on the remote). Nothing left to change:
   `git commit --allow-empty -m "ci: run checks"`.
3. Open the PR as a draft (`gh pr create --draft --base master`) if it does
   not exist yet, wait for the checks (`gh pr checks --watch`), fix failures
   with normal commits.
4. Only when every check is green: `gh pr ready` / ask for review.
   An ADR implementation PR also needs `docs/rollouts/ADR-NNN-<slug>.md` and
   a **Rollout plan** section in its description
   ([`writing-an-adr`](../writing-an-adr/SKILL.md) step 5); green CI without
   them is still a draft.

The owner says "no need to wait for CI"? Do steps 2–3 anyway, tell them the PR
stays a draft and you will mark it ready when the checks pass.

A PR that changes this skill or the rule itself: push the head without the
marker until the change is merged.

## Required checks stuck pending

GitHub leaves a required check pending ("Expected — Waiting for status",
merge state `BLOCKED`) when the head commit, or a commit in its push, carries
`[skip ci]`. Push an empty `ci: run checks` commit **on its own**, wait for the
checks (`gh pr checks --watch`), then merge. This applies to a docs-only PR
too: the marker is the default, the empty commit is the way out. A PR that is
not docs-only should never have had the marker on its head.

## Red flags

| Thought | Reality |
|---|---|
| "The diff is Markdown, so it is docs-only" | Not under `docs/runbooks/verdaccio*`, `docs/oidc-pocket-id.md` or outside the list. Run the check above. |
| "Mostly docs, one script changed — keep the marker" | One non-docs file and the head goes without the marker. |
| "`[skip ci]` means nothing to verify" | The marker skips PR title lint, commitlint and the Terraform module guard. Run them locally. |
| "Push the final commit together with the WIP commits" | One marker in the push skips it all. For a non-docs PR push the clean head on its own. |
| "Ready for review now, CI will run later" | Non-docs: review starts on a green head. Draft until then. |
| "CI is green, so the ADR implementation is ready" | Not without its rollout plan file and PR section. |
