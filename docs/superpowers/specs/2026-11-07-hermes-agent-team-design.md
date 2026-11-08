# Design: Hermes Agent team (ADR-029 open questions)

- **Date:** 2026-11-07
- **Status:** approved
- **Plan:** [2026-11-07-hermes-agent-team-plan.md](../plans/2026-11-07-hermes-agent-team-plan.md)
- **Related:** [ADR-029](../../decisions/ADR-029-hermes-agent.md),
  [ADR-030](../../decisions/ADR-030-hermes-postgres-state-follow-up.md)
  (Deferred Postgres/CNPG follow-up),
  [issue #72](https://github.com/vymarkov/k8s-homelab/issues/72),
  chart [jyje/hermes-agent-helm](https://github.com/jyje/hermes-agent-helm)
  `1.23.0`

## Problem

ADR-029 locked the chart (`jyje/hermes-agent` 1.23.0) and sketched a team
deploy, but left Q1–Q11 open. Implementation must not guess. This spec records
owner answers and the delivery approach.

## Goals

1. Close ADR-029 open questions with explicit decisions.
2. Define v1 as a **leader-only** roster entry behind an ApplicationSet list
   generator (length 1), expandable to leader + 2 members later.
3. Wire Pocket ID OIDC (dashboard), Telegram, OpenRouter, API `:8642`, Homepage,
   and enable **k3d + prod** overlays by default.
4. Keep primary storage as **SQLite on PVC**; point Postgres intent at ADR-030.

## Non-goals (v1)

- Member agents, Webapp, `team.sharedVolume` (RWX), Discord, Docker/DinD sandbox.
- Hermes conversation state on CNPG/Postgres (ADR-030).
- Terraform `helm_release` of the app.
- Skipping local k3d proof.

## Locked answers

| ID | Topic | Decision |
| --- | --- | --- |
| Roster | Shape | **Leader only now**; expand later to **leader + 2 members** (chart star team). |
| Delivery | GitOps | **ApplicationSet `hermes-roster`** (git files generator) from day one (v1 roster length = 1). |
| Q1 | Namespace | **`platform-apps`** (`createNamespace: "false"`). Reloader already watches it — annotations only. |
| Q2 | LLM | **OpenRouter** (one key in SopsSecret for the leader). |
| Q3 | Image | Override to **`nousresearch/hermes-agent:v0.23.0`** (digest-pinned); chart `appVersion` stays v0.22.5. |
| Q4 | Webapp | **Defer** — dashboard only. |
| Q5 | Messenger | **Telegram** (config-verified in chart; Discord is live-proven but not chosen). |
| Q6 | PVC | **20Gi** `local-path` for `HERMES_HOME`. |
| Q7 | API | **Expose** OpenAI-compatible API on Tailscale (`:8642`) + `API_SERVER_KEY` in SopsSecret. |
| Q8 | Prod | Enable **k3d and prod** by default in the implement PR (per-profile hosts). |
| Q9 | Member UI | When members exist: **leader Ingress + OIDC only**; members have no dashboard Ingress (no per-member OIDC). |
| Q10 | RWX | **`team.sharedVolume` off** until an RWX StorageClass exists. |
| Storage | DB | **SQLite only** officially in v0.23.0; Postgres follow-up = **ADR-030**. |

## Approach chosen

**ApplicationSet git-files roster** (approach 3), not a one-off single
Application and not scaffolding disabled member apps in `features.yaml` only.

Rejected:
- Approach 1 (single app, invent generator later) — owner chose generator now.
- Approach 2 (commit disabled members) — noise before roles are named.
- CNPG in v1 — not officially supported (ADR-030).

## Architecture

- Chart: `https://jyje.github.io/hermes-agent-helm`, `hermes-agent` **1.23.0**.
- Image: `docker.io/nousresearch/hermes-agent:v0.23.0` @
  `sha256:adb7890916de63245523492be8f68f9d2095fecbec4e2a6dab7960381f0fc002`.
- Namespace: **`platform-apps`**. Object names `hermes-leader` /
  `hermes-leader-*` (leader, `fullnameOverride`); later members
  `hermes-<role>` (ADR-019 naming).
- Roster in git: `argocd/apps/hermes-agent/roster/<name>.yaml` (v1:
  `leader.yaml`). ApplicationSet `hermes-roster`
  (`argocd/bootstrap/hermes-roster-applicationset.yaml`, git files generator x
  profile list; k3d patch in `argocd/profiles/k3d`) emits one Application per
  file (`hermes-leader`). Values: `argocd/apps/hermes-agent/values.yaml`,
  `values-<role>.yaml`, `values-{prod,k3d}.yaml`.
- Surfaces (leader):
  - Dashboard **9119** — Tailscale Ingress + Pocket ID **public PKCE** OIDC,
    group `hermes-users`, callback `/auth/callback`.
  - API **8642** — separate Tailscale host + `API_SERVER_KEY`.
  - Telegram bot token from Secret.
- State: 20Gi PVC, SQLite `state.db` under `HERMES_HOME`. `team.enabled: false`
  until members land; no shared RWX volume.
- TF (`hermes_agent_enabled`): ConfigMap `hermes-config` (issuer + public
  URLs), Secret `hermes-leader` (OpenRouter, Telegram, `API_SERVER_KEY`),
  Pocket ID group `hermes-users` + public client `hermes`, NetworkPolicy to
  9119/8642. No app Helm release. ADR-005 exception (per-cluster keys; same
  class as Verdaccio / GHA runners) — not a Git SopsSecret.
- Helm `extraEnvFrom` → Secret `hermes-leader`. Reloader annotations (ns
  already watched).
- Homepage: **leader dashboard** tile, group **Tools**.
- Overlays: k3d + prod **on**; hosts
  `hermes` / `hermes-api` (prod) and `hermes-${env}` / `hermes-api-${env}` (k3d).

## Data flow and failures

See brainstorming §3: browser→OIDC dashboard; client→API with key;
Telegram↔leader; pod→OpenRouter; durable state on PVC. Pocket ID down blocks
dashboard only. PVC loss wipes memory/sessions; keys remain in the TF Secret.

## Test plan (local k3d required)

Primary proof is the disposable cluster:

1. Docker up → `just k3d-up` → `eval "$(just k3d-env)"` → nodes Ready
   (`k3d-homelab-sandbox`).
2. Apply via **`examples/complete/`** only (never production Neon `terraform/`
   against k3d). Use `devbox run --`.
3. Generator creates one leader Application; Synced/Healthy.
4. Pod Ready; PVC 20Gi Bound; `hermes doctor` / helm test OK.
5. Homepage tile opens dashboard MagicDNS URL.
6. Pocket ID login for `hermes-users`; set `dashboard.trustedProxies` for
   Tailscale.
7. API host: success with key, fail without.
8. Telegram smoke + one OpenRouter round-trip.
9. Restart keeps `HERMES_HOME`.
10. Confirm prod overlay also enables Hermes with prod hostnames (git default
    on); still validate behavior on k3d before calling the implement PR done.

## Follow-ups (not this implement PR)

- Add two members to the roster list + Telegram loop-brake / `team.*` (still no
  member Ingress; still no RWX).
- Webapp when chart supports it cleanly.
- **ADR-030** when upstream ships Postgres state — evaluate CNPG.

## Self-review

- No TBDs for v1 decisions; member role names deferred until team expansion.
- Consistent with ADR-029 chart lock and ADR-030 Postgres deferral.
- Scope: one design → one implementation plan for leader + generator + TF/OIDC.
