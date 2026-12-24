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
  - A dedicated group + client (`allowed_user_groups`) as pocket-id-operator
    CRs in the app's own values
    ([ADR-037](../../../docs/decisions/ADR-037-pocket-id-operator.md)); name
    the group, client id and callback URLs. No shared or unrestricted client
    without an ADR exception
    ([docs/oidc-pocket-id.md](../../../docs/oidc-pocket-id.md)).
  - A chart that cannot carry the CRs goes into the central
    `pocket-id-clients` chart, gated on `var.<app>_enabled` (issue #109). No
    `pocketid_*` resource and no Terraform-seeded `*-oidc` Secret.
  - Coder: Pocket ID for UI login only; private clone = external auth
    ([ADR-009](../../../docs/decisions/ADR-009-coder-github-external-auth.md),
    exceptions in [ADR-007](../../../docs/decisions/ADR-007-coder-platform-k8s.md)).
  - Auth quirks (HTTPS callbacks, catalog vs native OIDC gaps, connector
    setup) go in Consequences, not only in the PR.
- **Facts are checked, not remembered.** Versions, chart names, env vars and
  edition limits come from docs or the published artifact, with the date in
  Findings. Docs silent → read the source at the pinned tag. Only what neither
  settles goes to Open questions, with the Test plan step that will settle it.
- **Network path the workload uses** (ClusterIP, Ingress, tailnet): scheme,
  who terminates TLS, and whether the client rejects HTTP. A "check later"
  note is not a Decision.
- **Publishing a binary or image** → license and digest path in Decision:
  in-repo image/workflow pattern, whether `workflow_dispatch` already exists
  on the default branch, and whether a public ghcr package may carry that
  binary.

### Research before any owner question

Finish this pass **before** the first owner question and **before** drafting
Decision. A question whose options still depend on an unresearched fact is
not ready — look it up, then ask.

1. Render the pinned chart (`helm template`): objects the pod reads, probes,
   `extraInitContainers` vs `initContainers`, which container each
   volumeMount hits, `bootstrap.overwrite` / seeded files.
2. GitOps path for any new Secret or ConfigMap: ApplicationSet sources,
   `secretsPath` / `esoSecretsPath`, public repo vs `*.enc.yaml` (ADR-034).
3. Files added to the pod: discovery path, PVC overlay of that path, whether
   they survive rebuild.
4. Source at the pinned tag: auth (SSO vs API key), secret precedence,
   generated-if-missing secrets, fail-open start.
5. Image contents vs assumed tools (`bw`, `mise`, plugins).
6. In-repo house style for images, mise, workflows.
7. Reloader annotations from the **rendered** objects, not from values.
8. DR vs sync-wave / auto-sync: what actually holds the app down.

Then classify every remaining gap:

| Kind | Where it goes | Ask the owner? |
|---|---|---|
| Lookup (code, chart, docs, license, GitHub Actions) | Findings or Decision | No |
| House style that does not violate an ADR | Decision, with the pattern named | No |
| Owner policy: trust, irreversible exception, product goal, who operates a step | One intake set (step 4) | Yes, once |

## 4. Open questions — one intake, not a drip

Ask **after** the research pass, **before** drafting Decision. Assemble the
**complete** owner-policy set first; then ask one at a time:

- 2–4 concrete options, each with cost and what it rules out;
- a free-form "something else" option;
- mark your recommendation and why;
- record the answer in Decision. Never mark the ADR Accepted yourself.

Do **not** start asking until every option is a real path you already
checked (chart key, GitOps source, image pattern, license). Splitting a
question mid-intake because the first options were guesses means the
research pass was incomplete — stop, look up, then resume with the
corrected set.

After the owner answers the set:

- draft Decision with those answers; omit "Open questions" if none remain;
- leftover lookup gaps become Test plan gates or Findings "unknown", not
  new questions;
- do not re-ask an answered choice after a review cycle.

**No new owner questions mid-process** except a verified review finding
that is owner-policy **and** the research checklist could not have caught.
Lookup Must-fix from review → you edit. Do not ask "fix" / "go" when
the owner already told you to draft or fix.

The owner **accepts** the draft only after the review in step 6. Intake
before the draft is required; sending an unanswered-questions draft for
acceptance is not.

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
a required [`cross-critique`](../cross-critique/SKILL.md) round, before the
owner accepts the draft. Intake (step 4) already happened. Procedure
and reviewer brief: [REVIEW.md](REVIEW.md). Done when the synthesis leaves no
Must-fix in the ADR text — leftover lookup is edited, leftover unknown is a
Test plan gate, and only a policy choice the research checklist could not
have caught stays as a follow-up question — and the Status is still
`Proposed`.

The coordinator runs this step. A child that drafted the ADR does steps 1–4
and returns the draft with Decision filled from the intake; it launches no
reviewers itself.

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
| "Ask now, research the options after they pick" | Options must be real paths. Research first (step 3); then one intake (step 4). |
| "Review found a gap, so ask how to handle it" | Lookup and house style are edits. New owner questions only if the checklist could not have caught a policy choice. |
| "Remind them of Q1 so we can proceed" | Do not re-ask an answered choice. Record it in Decision. |
| "One more question, then the set is done" | The set is assembled before the first ask. Growth after intake is a failed research pass. |
| "House style is unclear, ask which image pattern" | Name the in-repo pattern in Decision. Ask only when two patterns conflict or one would violate an ADR. |
