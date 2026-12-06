---
name: committing-and-pushing
description: Use when committing or pushing in k8s-homelab — writing a commit subject or PR title, deciding whether a commit gets `[skip ci]`, pushing work in progress, opening a PR, marking it ready or asking for review; or when a PR's required checks stay pending ("Expected — Waiting for status") or never ran.
---

# Committing and pushing

## Overview

CI minutes are spent only on commits someone will look at, and review starts
only on a head commit whose CI ran and passed.

## Commit subject and PR title

`type(scope): description`, Conventional Commits (ADR-032,
`commitlint.config.mjs`). The whole header stays within **100 characters**,
including a ` [skip ci]` suffix. The PR title follows the same form
(`conventional-commits.yaml` lints it). Commit bodies: optional
`commit-message-storyteller` skill.

## `[skip ci]`, per commit

| Commit | Subject ends with ` [skip ci]` |
|---|---|
| Work in progress, intermediate steps, notes, docs you will verify later — you will not look at its CI | yes |
| The head commit you hand to review or mark ready | **no, never** |
| Not sure | no |

GitHub skips a whole push when a commit in it carries the marker, and a PR's
checks when its head commit does. A skipped head leaves required checks
pending, so the PR cannot merge.

## Before you ask for review or mark a PR ready

1. Run the local equivalents, inside devbox:
   ```bash
   devbox run -- npx commitlint --from origin/master --to HEAD
   for s in check-homepage-appset check-homepage-tf check-homepage-manifests check-gha-runners \
            check-argocd-code-repo check-argocd-overlay-tf check-backstage; do
     devbox run -- bash "scripts/$s.sh" >/dev/null && echo "ok $s" || echo "FAIL $s"; done
   devbox run -- bash scripts/check-features-overlays.sh --against origin/master
   ```
   App or platform change: the `testing-app-changes` skill runs the full set.
2. Make the head a normal commit and push it **on its own** (after any
   skipped commits are already on the remote). Nothing left to change:
   `git commit --allow-empty -m "ci: run checks"`.
3. Open the PR as a draft (`gh pr create --draft --base master`) if it does
   not exist yet, wait for the checks (`gh pr checks --watch`), fix failures
   with normal commits.
4. Only when every check is green: `gh pr ready` / ask for review.

The owner says "no need to wait for CI"? Do steps 2–3 anyway, tell them the PR
stays a draft and you will mark it ready when the checks pass.

## Required checks stuck pending

The head commit (or a commit in its push) carries `[skip ci]`. Push an empty
`ci: run checks` commit on its own.

## Red flags

| Thought | Reality |
|---|---|
| "Docs only, CI is pointless — mark it ready on the `[skip ci]` head" | Required checks stay pending; the PR cannot merge. Run CI first. |
| "Push the final commit together with the WIP commits" | One marker in the push skips it all. Push the clean head on its own. |
| "Ready for review now, CI will run later" | Review starts on a green head, not before. Draft until then. |
