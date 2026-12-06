---
name: writing-an-adr
description: Use when writing, drafting, amending or reviewing an Architecture Decision Record in k8s-homelab (docs/decisions/ADR-NNN-*.md) — choosing the next ADR number, deciding on a new app or tool, recording an owner decision, or when an ADR number collides with another branch or open PR.
---

# Writing an ADR

## Overview

ADRs live in `docs/decisions/ADR-NNN-<slug>.md`. The owner accepts them; an
agent proposes. Write the ADR on a branch from `origin/master`, not on top of
another feature branch.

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
## Options            (each with the cost, not only the benefit)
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
  every Secret and ConfigMap on the workload metadata annotations; say the
  namespace is already watched (`homepage`, `platform-apps`, `atuin`, `coder`,
  `pocket-id`) or why Reloader is out of scope. "Manual rollout restart" is
  not the default path.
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
  Findings. Unchecked → say so in Open questions.

## 4. Open questions — ask, don't guess

When the decision needs the owner, ask in the session instead of assuming:

- one question at a time, with 2–4 concrete options;
- each option states its cost and what it rules out, not only the benefit;
- always include a free-form "something else" option for the owner's own
  answer;
- mark your recommendation and why;
- record the answer in Decision (or keep it under "Open questions for the
  owner" while it is unanswered). Never mark the ADR Accepted yourself.

```markdown
## Open questions for the owner

1. <question>
   - A: <option> — cost / rules out
   - B: <option> — cost / rules out
   - Something else: <owner's answer>
   - Recommendation: <A/B> because <reason>
```

## Red flags

| Thought | Reality |
|---|---|
| "Highest file on master is 040, so 041" | Open PRs hold numbers too. Run the command in step 1. |
| "Fill the gap at 031" | Gaps are often held by open PRs or deleted ADRs. Never reuse. |
| "Edition limits from memory are fine for a short ADR" | Check and cite, or list it as an open question. |
| "OIDC later, no need to mention it" | Record that it was evaluated and why it is deferred. |
| "Mark it Accepted, the owner asked for it" | Asking for an ADR is not accepting its decision. Proposed. |
| "The owner is busy — pick a sensible default" | Ask with options (step 4); an unanswered question stays open, not decided. |
