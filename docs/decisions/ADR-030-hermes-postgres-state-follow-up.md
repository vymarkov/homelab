# ADR-030: Follow-up — Hermes conversation state on PostgreSQL (CNPG)

- Status: Deferred — wait for upstream to ship an official PostgreSQL state
  backend; do not implement on `v0.23.0`
- Date: 2026-11-07
- Deciders: Vitaly Markov
- Related:
  - [issue #72](https://github.com/vymarkov/k8s-homelab/issues/72)
  - [ADR-029](ADR-029-hermes-agent.md) (Hermes team via `jyje/hermes-agent-helm`;
    v1 = SQLite on PVC)
  - [ADR-006](ADR-006-pocket-id-oidc-deploy-order.md) (shared CNPG pattern)
  - Design: [2026-11-07-hermes-agent-team-design.md](../superpowers/specs/2026-11-07-hermes-agent-team-design.md)
- Trigger: During ADR-029 open-question review, Vitaly asked whether Hermes
  supports Postgres as primary storage and requested a **follow-up ADR** even
  though v1 stays on SQLite.

## Context

Hermes Agent’s **official** primary session/state store in released
**v0.23.0** is **SQLite** at `$HERMES_HOME/state.db` (plus other files under
`HERMES_HOME`). Config `database:` only tunes SQLite journal/sync. Upstream
docs for session storage describe that model.

Optional PostgreSQL conversation/state backends appear only as **open**
upstream PRs (e.g. [#150650](https://github.com/NousResearch/hermes-agent/pull/150650),
[#39301](https://github.com/NousResearch/hermes-agent/pull/39301)) — not as a
shipped, documented default in the pin ADR-029 uses. An unrelated
`optional-mcps/prisma-postgres` skill is **not** Hermes primary storage.

The lab already runs shared **CloudNativePG** for other apps (Pocket ID,
Atuin, …). If/when Hermes officially supports Postgres state, CNPG is the
natural place to put it (own database + role, Atuin-style), while a smaller
PVC may still be needed for non-DB home files (skills, `SOUL.md`, etc.) unless
upstream documents a pure-DB home.

## Decision

1. **Do not** wire Hermes to CNPG or any Postgres DSN in the ADR-029
   implement PR. v1 storage remains **PVC + SQLite** (see ADR-029 / team
   design).
2. **Record this follow-up:** when Nous ships and documents an official
   PostgreSQL (or other SQL) **state backend** in a release we are willing to
   run, open an implement ADR amendment (or superseding ADR) that:
   - pins the Hermes version + required optional extra
     (`hermes-agent[postgres]` / env DSN name as upstream specifies);
   - adds a CNPG `Database` + role `SopsSecret` (shared cluster, own DB);
   - puts the DSN in the app `SopsSecret` (ADR-005);
   - re-states what still must live on a volume vs in the DB;
   - proves on **k3d** (`examples/complete`) before relying on prod.
3. Until that gate passes, treat any git `state_backend: postgres` snippets or
   third-party blog posts as **non-binding**.

## Alternatives considered

1. **CNPG in v1 anyway** — Rejected: no official backend in `v0.23.0`; would
   be speculative and hard to support.
2. **Skip a follow-up ADR** — Rejected: Vitaly asked to record the intent.
3. **External managed Postgres (Neon) for Hermes state** — Deferred with the
   same upstream gate; lab default for app DBs is in-cluster CNPG unless a
   later ADR says otherwise.

## Consequences

- ADR-029 implement work stays simpler (PVC only).
- Future Postgres work is expected, not forgotten: track against upstream
  release notes + this ADR.
- Migrating an existing SQLite `HERMES_HOME` will need upstream’s migration
  story (`hermes migrate …` or equivalent); do not invent a one-off dump
  without that.

## Open questions (only when un-deferring)

1. Exact upstream config keys / DSN env for the shipped release.
2. One CNPG database per agent vs one DB with per-profile schemas.
3. Whether skills/memory files still require a PVC after Postgres state lands.
4. Backup: CNPG `ScheduledBackup` vs PVC snapshots for remaining files.
