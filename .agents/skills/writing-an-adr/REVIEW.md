# Reviewing an ADR before the owner

Reviewers only read. You, the coordinator, launch them, verify their claims,
synthesize, and are the only one who edits the ADR.

## 1. Mechanical check

The number is still free (SKILL.md step 1), the step 2 headings are present,
every local link resolves, and the Status is `Proposed`.

## 2. Round 1 — independent reports

Launch two reviewers in parallel. Each is a new child with an explicitly
selected model from a **different provider** (the Review class in
[model-choice.md](../../../docs/agents/model-choice.md)).
Both get the same brief (below), and neither sees the other's report. List in
the brief the choices the owner already made, so reviewers check how the ADR
records them instead of reopening them.

## 3. Verify before relaying

For every Must-fix that would change the Decision or an open question, open
the cited source yourself (repo `file:line`, code at the pinned tag). The
synthesis says which findings you verified.

## 4. Round 2 — cross-critique (required)

Run the [`cross-critique`](../cross-critique/SKILL.md) skill on the two
round-1 reports for every ADR, including when they agree — its "skip when
proposals agree" rule does not apply here. Send each reviewer the other's
report, not its own, through the same child, which keeps its context.

## 5. Synthesis

Use cross-critique's final answer template, verdict first, and add a table of
findings by both reviewers and by one.

Classify each remaining item before it reaches the owner:

- Lookup or house style (chart, source at the pinned tag, in-repo image
  pattern, Reloader, GitOps path) → coordinator edits the ADR. Not a new
  open question.
- Already answered by the owner → check the ADR records it; do not reopen.
- Caught by SKILL.md step 3's research checklist → you missed the pass;
  look it up now.
- Owner policy the checklist could not have caught → one follow-up
  question, added to Open questions with cost and a recommendation.

Each leftover unknown is a Test plan gate or that single follow-up.
Edit on the owner's go when they asked for a fix; do not wait for
"виправ". Review again after the owner answers the follow-up set, not
after every edit, and not to re-ask answered choices.

## Reviewer brief

Fill the placeholders and pass it as each round-1 task:

> Read-only review of a Proposed ADR: `<absolute path>` on branch `<branch>`.
> Already decided by the owner — check the ADR records it correctly, do not
> reopen it: `<choices>`.
> Check against `AGENTS.md`, `.agents/skills/writing-an-adr/SKILL.md` steps
> 2–4, `docs/agents/secret-exceptions.md` and every repo file the ADR cites.
> Verify every factual claim and link against the repo and external sources
at the pinned versions (docs, release notes, source code at the tag).
> Hunt gaps: security and blast radius, failure modes (dependency outage,
> fail-open start, DR order), rotation, cutover and rollback, Test plan
> coverage, open questions with honest costs.
> Answer in `<owner's language>`: Must-fix / Should-fix / Nit, at most five
> each, each as `file:line — problem — concrete fix` with a source for every
> factual claim; mark what you could not verify as unknown. End with one
> line: ready for the owner or not.
