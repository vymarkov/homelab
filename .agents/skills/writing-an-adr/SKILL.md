---
name: writing-an-adr
description: Use when drafting, amending or reviewing a k8s-homelab ADR, resolving ADR number collisions, assessing an ADR implementation for merge, or preparing a GitHub release containing ADR implementations.
---

# Writing an ADR

## Overview

ADRs live in `docs/decisions/ADR-NNN-<slug>.md`. The owner accepts them; an
agent proposes. Write the ADR on a branch from `origin/master`, not on top of
another feature branch.

An implementation is merge-ready only with consumer upgrade instructions;
its release is complete only when consumers can retrieve those instructions.

## 1. Number

Open PRs reserve numbers before they merge (several already collide on
`master`). Take the highest number on `master` **or** in any open PR, plus one:

```bash
git fetch -q origin master
{ git ls-tree --name-only origin/master docs/decisions/
  gh pr list --state open --limit 100 --json files --jq '.[].files[].path'
} | grep -o 'ADR-[0-9]\{3\}' | sort -u | tail -1
```

Do not reuse a gap. Amending an existing decision → edit that ADR (an
"Amendment (date)" section) or a new ADR that supersedes it and says so in
both files.

## 2. Shape

```markdown
# ADR-NNN: <decision in a few words>

- Status: Proposed
- Date: YYYY-MM-DD
- Deciders: owner
- Related:
  - [ADR-0XX](ADR-0XX-….md) (why it matters here)

## Context            (with "### Findings (checked YYYY-MM-DD)": versions, docs, edition)
## Options            (each with its cost; include ones rejected in earlier ADRs or threads)
## Decision
## Consequences
## Open questions for the owner   (omit when none; format in step 4)
## Test plan          (k3d evidence that proves it; see testing-app-changes)
```

Status changes to `Accepted (owner, YYYY-MM-DD)` only when the owner says so.

## 3. Required content

- **Edition gate.** Before the decision depends on a product feature, confirm
  it exists on the **edition this lab runs** (vendor docs or pricing page).
  Write the edition and the source URL in Findings. Higher tier only → defer,
  or an explicit upgrade exception. Example: Coder CE allows one external auth
  provider; more need Premium
  ([external auth](https://coder.com/docs/admin/external-auth)).
- **App mounts Secrets / ConfigMaps → Reloader (ADR-015)** in Decision: name
  every Secret and ConfigMap the **rendered** workload reads on its metadata
  annotations — `helm template` the pinned chart, since charts add their own
  (`<fullname>-config`, `<fullname>-env`) that values never mention. Say the
  namespace is already watched
  ([reloader values](../../../argocd/platform/reloader/values.yaml)) or why
  Reloader is out of scope. "Manual rollout restart" is not the default path.
- **Swapping a source (secret, config, data) → cutover** in Decision: which
  source wins while both run, when each legacy copy is removed, how a failed
  new source surfaces instead of hiding behind old values, and rollback after
  removal. A new secret path is an ADR-005 exception: name the
  [secret-exceptions.md](../../../docs/agents/secret-exceptions.md) update and
  who else in a shared namespace (ADR-019) can mount the Secret.
- **Files the decision adds to a pod** (plugin, binary, seeded config): name
  where each lives, how the app discovers it, and that it survives pod
  recreation and PVC rebuild.
- **Database → one URI** in one Secret key (`changing-app-secrets`). Chart
  only takes split host/user/password → an open question for the owner, not a
  decision.
- **People log in → OIDC with Pocket ID**, evaluated in Decision or
  Consequences even when deferred:
  - IdP on shared CNPG; OIDC apps stay disabled until Pocket ID is Healthy;
    consumers at sync wave **≥ 10**
    ([ADR-006](../../../docs/decisions/ADR-006-pocket-id-oidc-deploy-order.md)).
  - A dedicated group + client (`allowed_user_groups`), Terraform Layer 3
    (`terraform/pocketid-oidc.tf`); name the group, client id and callback
    URLs. No shared or unrestricted client without an ADR exception
    ([docs/oidc-pocket-id.md](../../../docs/oidc-pocket-id.md)).
  - Group, client, TF-seeded Secret and outputs gated on
    `var.pocketid_oidc_enabled && var.<app>_enabled` (issue #109); the group
    `depends_on` the one always-created seed group (ADR-006 401 race).
  - Coder: Pocket ID for UI login only; private clone = external auth
    ([ADR-009](../../../docs/decisions/ADR-009-coder-github-external-auth.md),
    exceptions in [ADR-007](../../../docs/decisions/ADR-007-coder-platform-k8s.md)).
  - Auth quirks (HTTPS callbacks, catalog vs native OIDC gaps, connector
    setup) go in Consequences, not only in the PR.
- **Facts are checked, not remembered.** Versions, chart names, env vars and
  edition limits come from docs or the published artifact, with the date in
  Findings. Docs silent → read the source at the pinned tag. Only what neither
  settles goes to Open questions, with the Test plan step that will settle it.

## 4. Open questions — ask, don't guess

When the decision needs the owner, ask in the session instead of assuming:

- one question at a time, with 2–4 concrete options;
- each option states its cost and what it rules out, not only the benefit;
- always include a free-form "something else" option for the owner's own
  answer;
- mark your recommendation and why;
- record the answer in Decision (or keep it under "Open questions for the
  owner" while it is unanswered). Never mark the ADR Accepted yourself.

The owner sees the draft only after the review in step 6.

```markdown
## Open questions for the owner

1. <question>
   - A: <option> — cost / rules out
   - B: <option> — cost / rules out
   - Something else: <owner's answer>
   - Recommendation: <A/B> because <reason>
```

## 5. Rollout plan — required after implementation, before merge

After implementation and required checks (including sandbox proof where
applicable), commit `docs/rollouts/ADR-NNN-<slug>.md` in the implementation PR.
Base it on the final code. A consumer or their agent must be able to upgrade
their Terraform deployment without this conversation or private lab access.

### Required plan sections

| Section | Required content |
|---|---|
| Scope | ADR/PR links, supported starting versions, target release, affected components, breaking changes and downtime. An unassigned tag stays explicitly pending until publication. |
| Prerequisites | Tools, cluster dependencies, access, backups and recovery checks; placeholders for consumer-specific values, never secrets. |
| Upgrade | Ordered steps and concrete commands with working directory, target context and expected results: module source/version, inputs/outputs, secrets, feature flags, state/data migrations and Terraform/Argo CD ordering. Run Terraform from the consumer's root module, never this repository's reusable `terraform/`. |
| Verification | Plan review before apply, health checks, success and stop criteria per stage; links to test evidence, distinguishing verified steps from untested consumer-specific steps. |
| Recovery | Rollback procedure, state/data restoration and irreversible actions. Downgrading the module is not proof that a data migration can be reversed. |

If no manual migration is needed, say so and include the normal version
upgrade and verification steps. The plan is still required.

### Required delivery artifacts

| Gate | Required artifacts |
|---|---|
| Merge readiness | Committed Markdown plan; **Rollout plan** section in the PR description linking it and summarizing consumer actions. Update both whenever implementation changes. Missing or stale guidance blocks readiness. |
| GitHub release publication | Final Markdown plan attached as a **release asset**; **Rollout plans** section in the release description linking the asset and file at the release tag, with a short upgrade summary. Resolve pending versions and verify links and asset downloads. |

For a release containing multiple ADR implementations, include every plan
and state their execution order or independence, including migration-free
changes. A link to an ADR or PR alone does not supply these artifacts.
Preparing them does not authorize merging, publishing or upgrading a deployment.

## 6. Review before the owner

Every draft gets two independent reviewers on different model providers, then
a required [`cross-critique`](../cross-critique/SKILL.md) round, before the PR
puts questions to the owner. Procedure
and reviewer brief: [REVIEW.md](REVIEW.md). Done when the synthesis leaves no
Must-fix in the ADR text — each remaining item is an open question or a Test
plan gate — and the Status is still `Proposed`.

The coordinator runs this step. A child that drafted the ADR stops after
step 4 and returns the draft; it launches no reviewers itself.

## Red flags

| Thought | Reality |
|---|---|
| "Highest file on master is 040, so 041" | Open PRs hold numbers too. Run the command in step 1. |
| "Fill the gap at 031" | Gaps are often held by open PRs or deleted ADRs. Never reuse. |
| "Edition limits from memory are fine for a short ADR" | Check and cite, or list it as an open question. |
| "OIDC later, no need to mention it" | Record that it was evaluated and why it is deferred. |
| "Mark it Accepted, the owner asked for it" | Asking for an ADR is not accepting its decision. Proposed. |
| "The owner is busy — pick a sensible default" | Ask with options (step 4); an unanswered question stays open, not decided. |
| "CI and k3d passed; an optional output needs no delivery document" | Every completed ADR implementation needs the plan and PR section, including migration-free changes (step 5). |
| "The release already links the ADR and PR; no assets are needed" | Publish the Markdown plan as a release asset and link it from the release description (step 5). |
| "I reviewed it myself; that's enough" | Two reviewers on different providers, then cross-critique (step 6). |
| "The reviewers agree; skip round 2" | Cross-critique is required for every ADR (step 6). |
| "A reviewer said it, so relay it" | Check the cited source before a finding changes the Decision or an open question. |
| "Unverified — ask the owner" | Read the source at the pinned tag first; ask only what code and docs cannot settle. |
