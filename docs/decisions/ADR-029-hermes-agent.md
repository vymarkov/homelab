# ADR-029: Deploy a Hermes Agent team (Nous Research) via `jyje/hermes-agent-helm`

- Status: Proposed — **chart locked**; open questions **locked** 2026-11-07
  (design [2026-11-07-hermes-agent-team-design.md](../superpowers/specs/2026-11-07-hermes-agent-team-design.md));
  stays Proposed until the implement PR merges. Postgres/CNPG =
  [ADR-030](ADR-030-hermes-postgres-state-follow-up.md) (Deferred).
- Date: 2026-11-07
- Deciders: owner
- Related:
  - [issue #72](https://github.com/vymarkov/k8s-homelab/issues/72)
  - Chart docs: [Hermes Agent chart](https://jyje.github.io/hermes-agent-helm/chart/),
    [Setting up a Hermes team](https://jyje.github.io/hermes-agent-helm/advanced/teams/)
  - Design: [2026-11-07-hermes-agent-team-design.md](../superpowers/specs/2026-11-07-hermes-agent-team-design.md)
  - [ADR-030](ADR-030-hermes-postgres-state-follow-up.md) (Postgres state follow-up)
  - [ADR-002](ADR-002-argocd-gitops-minimal-terraform.md) (Argo CD GitOps, minimal Terraform)
  - [ADR-003](ADR-003-two-command-platform-bootstrap.md) (platform vs day-2)
  - [ADR-005](ADR-005-sops-in-cluster.md) (SOPS / `SopsSecret`)
  - [ADR-006](ADR-006-pocket-id-oidc-deploy-order.md) (Pocket ID; consumers wave ≥ 10)
  - [ADR-010](ADR-010-cursor-my-machines-dind.md) / [ADR-027](ADR-027-github-self-hosted-runners.md)
    (privileged DinD — **not** reused here)
  - [ADR-013](ADR-013-homepage-dashboard.md) (Homepage annotations)
  - [ADR-015](ADR-015-stakater-reloader.md) (Reloader namespace list)
  - [ADR-019](ADR-019-shared-platform-namespaces.md) (shared namespaces)
  - [ADR-026](ADR-026-verdaccio-npm-registry.md) (`features.yaml` +
    `features.<profile>.yaml`; overlays may set `name`, `enabled`, optional
    `valueFiles`)
  - [ADR-028](ADR-028-onetimesecret.md) (day-2 chart Ingress + layered
    `valueFiles`; OIDC consumer pattern)
- Trigger: open TODO.md item and issue #72 — record the decision **before**
  implementation. The owner chose the chart after comparing community options for
  a **team** of agents (2026-11-07). Open questions closed in brainstorming
  the same day. This pass is docs + TODO only. It does not install the app.

## Recommendation

1. **Chart (locked):** community **`jyje/hermes-agent` `1.23.0`** from the
   **HTTP** repo `https://jyje.github.io/hermes-agent-helm` (tgz digest
   `sha256:954d34500e30c50044ac6b812e89dc3a66dcba5169257e33f3fe80ffac09b8f4`,
   Artifact Hub license MIT). **Not** an official Nous chart (there is none).
   **Not** `ultraworkers/hermes-agent-helm-chart`, `duyet/hermes-agent`, or
   `stubbi/hermes-operator` for v1. OCI
   `oci://ghcr.io/jyje/hermes-agent-helm/hermes-agent` exists; prefer HTTP
   `chartRepo` to match Atuin / Pocket ID / Reloader ApplicationSet rows.
2. **Topology:** Hermes is single-writer (`replicaCount: 1` forever). v1 =
   **leader only**. Later = chart-native **leader + 2 members** (star team;
   Telegram bus). Multi-bot topology is **experimental** upstream.
   `team.sharedVolume` stays **off** (no RWX on `local-path`).
3. **GitOps:** ApplicationSet **`hermes-roster`** (git files generator over
   `argocd/apps/hermes-agent/roster/`; v1 = `leader.yaml`) patterned on upstream `examples/argocd/hermes-team.yaml`, plus profile
   overlays (ADR-026). **Enable k3d and prod by default** in the implement PR
   (per-profile Ingress hosts). No Terraform `helm_release` of the app.
4. Pin the app image to **`docker.io/nousresearch/hermes-agent:v0.23.0`**
   (manifest list `@sha256:adb7890916de63245523492be8f68f9d2095fecbec4e2a6dab7960381f0fc002`).
   Chart `appVersion` is still **v0.22.5** — override in Git. License **MIT**.
5. **Dashboard auth = Pocket ID OIDC** on the **leader only**:
   `dashboard.auth.provider: oidc`, public **PKCE** client, callback
   `/auth/callback`, group `hermes-users`. Members (later) get **no** Ingress
   and **no** OIDC client. Also expose API **8642** on Tailscale with
   `API_SERVER_KEY`. Homepage tile for the **leader dashboard** (group Tools).
6. **Storage:** PVC **20Gi** `local-path` for `HERMES_HOME` (official primary
   store = **SQLite** `state.db`). **No** CNPG in v1 — see **ADR-030**.
7. **Secrets:** SopsSecret → Secret for OpenRouter, Telegram bot token,
   `API_SERVER_KEY`; `extraEnvFrom`. Pocket ID client is **public** — no TF
   OIDC Secret. Reloader **annotations** (ns is `platform-apps`, already
   watched).
8. **Sandbox:** `terminal.backend: local` only. No Docker socket / DinD.
9. Namespace **`platform-apps`** (`createNamespace: "false"`). Messenger =
   **Telegram**. Webapp **deferred**.

## Context

Issue #72 asks to record how to deploy
[Hermes Agent](https://hermes-agent.nousresearch.com/) (Nous Research) before
implementation. The owner wants a **team** of agents, not a single gateway, and
locked packaging on **`jyje/hermes-agent-helm`** (2026-11-07) because it is
the only well-defined chart with first-class team values, templates, and
ArgoCD roster examples.

Hermes is a personal multi-surface LLM agent: gateway for
Telegram/Discord/Slack/…, persistent memory/skills under `HERMES_HOME`, a
management dashboard (and, from **v0.23.0**, an optional Webapp). It is
**MIT** open source; Nous Portal paid tiers are optional hosted
credit/hosting — not required to self-host.

The lab already has Argo day-2 apps (ADR-002/003), SOPS in-cluster (ADR-005),
Pocket ID (ADR-006), Homepage (ADR-013), Reloader (ADR-015), shared namespaces
(ADR-019), and per-profile feature overlays (ADR-026).

Edition gate (AGENTS.md): Hermes Agent OSS **MIT**; community chart **MIT**.
No paid-edition feature is required for the v1 path below. Model spend is the
operator’s provider bill (OpenRouter / Anthropic / OpenAI / …), not a Hermes
license tier.

### Findings (checked 2026-11-07 from docs + published artifacts; **not**
installed on k3d in this docs pass)

- **F1. No official Helm chart.** Nous docs cover `install.sh`, Desktop,
  Docker/Compose, and Nix. Kubernetes is community-only. Charts compared
  2026-11-07: `jyje/hermes-agent-helm` (Artifact Hub verified publisher, OCI
  + HTTP, **team** docs/values), `ultraworkers/hermes-agent-helm-chart`
  (★152, single-tenant / optional CRDs, no team protocol),
  `duyet/hermes-agent` (0.1.6, simple single agent),
  `stubbi/hermes-operator` (fleet operator, different product). None are
  backed by Nous. **the owner locked jyje.**
- **F2. Locked chart pin + team primitives.** `hermes-agent` **1.23.0**
  published **2026-11-02**, `appVersion: v0.22.5`, HTTP tgz digest above.
  Single replica per release (`replicaCount: 1`). ConfigMap for partial
  `config.yaml` / `SOUL.md`, Secret / `extraEnvFrom`, PVC or StatefulSet for
  `HERMES_HOME`, optional Service + Ingress / HTTPRoute, NetworkPolicy,
  `helm test` (`hermes doctor`). Team-specific: `team.enabled`,
  `templates/team-skill-configmap.yaml`, `templates/team-shared-pvc.yaml`,
  `_team.tpl`, overlays `values-team-leader.yaml` /
  `values-team-member.yaml` / `values-multi-agent-collab.yaml` (+ Telegram
  team variants), Argo examples `hermes-team.yaml` /
  `hermes-collab-pair.yaml`. Docs:
  [advanced/teams](https://jyje.github.io/hermes-agent-helm/advanced/teams/).
- **F3. Upstream image lag.** Hermes **v0.23.0** (“Hearth”) published
  **2026-11-05** (`nousresearch/hermes-agent:v0.23.0`, index digest
  `sha256:adb78909…`). Chart still defaults to **v0.22.5** (index
  `sha256:9c556157…`). Override the image in values; do not wait on the chart
  `appVersion` for the first implement PR unless the owner prefers chart-default
  only (open question Q3).
- **F4. State model.** Official Docker docs: all mutable state under one
  host path mounted at `/opt/data` (`HERMES_HOME`) — config, API keys on
  disk, sessions (SQLite), skills, memories. Single-writer; one replica.
  Losing the PVC loses agent memory/history (SopsSecret still holds provider
  keys in Git). No requirement for PostgreSQL for the core gateway.
- **F5. Dashboard auth (native OIDC).** On a non-loopback bind, auth is
  mandatory. Providers: `basic`, Nous Portal `oauth`, self-hosted `oidc`
  (`HERMES_DASHBOARD_OIDC_ISSUER` + `HERMES_DASHBOARD_OIDC_CLIENT_ID`, public
  PKCE, no secret). Discovery at `{issuer}/.well-known/openid-configuration`.
  Callback path **`/auth/callback`**. Chart example
  `values-ingress-oidc.yaml` sets `dashboard.auth.provider: oidc` and
  `config.dashboard.oauth.self_hosted.{issuer,client_id}`. **No user
  allowlist in Hermes** — restrict at the IdP. Signed-in dashboard shows
  API keys and can drive Chat / hooks ⇒ treat dashboard login as
  **shell-equivalent** on the pod.
- **F6. Pocket ID fit.** Lab IdP is Pocket ID (ADR-006). Existing TF clients
  are confidential (`is_public = false`) with PKCE. Hermes wants a **public**
  PKCE client (`is_public = true`, no secret stored). Group
  `allowed_user_groups` still works. Issuer = `local.pocket_id_app_url`
  (MagicDNS, HTTPS, no trailing-slash mismatch beyond upstream’s tolerance).
  Consumer wave **≥ 10**. OIDC discovery from the Hermes pod to Pocket ID
  MagicDNS needs the same Tailscale DNS path as Coder/Backstage (prod
  DNSConfig; k3d via host/upstream DNS — prove on implement).
- **F7. Terminal / sandbox.** Chart runs `terminal.backend: local` (commands
  inside the pod). Docker-socket backend is **intentionally unsupported**
  in-cluster. Do not copy ADR-010/027 privileged DinD into this namespace for
  v1.
- **F8. Surfaces for v1.** Dashboard port **9119** is the chart’s first-class
  Ingress target (expose at least the **leader**). Gateway API **8642**
  (`apiServer`) stays off unless the owner wants it (Q7). **Team bus:** Discord
  is live-proven for multi-bot; each agent needs its own bot token + user ID
  and the four loop-brake env vars (`DISCORD_ALLOW_BOTS=mentions`,
  `DISCORD_THREAD_REQUIRE_MENTION=true`, `DISCORD_REPLY_TO_MODE=off`,
  `DISCORD_ALLOW_MENTION_REPLIED_USER=false`). Without a messenger, chart
  “team” mode has no handoff channel — Discord (or Telegram) is required for
  a real team (Q5). Upstream **Webapp** ships in **v0.23.0**, off by default
  — **defer** (Q4).
- **F9. Secrets vs chart `env`.** Chart can render keys into its Secret from
  `.Values.env`. That fights ADR-005 if real keys land in Git. Use
  placeholders or omit provider keys from `env`, and inject the real Secret
  with `extraEnvFrom` from a SOPS-materialized Secret (chart documents this
  for SealedSecret; we use `SopsSecret` / isindir operator instead). One
  Secret (or SopsSecret) **per agent release**.
- **F10. Trusted proxies / Ingress.** Behind TLS-terminating Ingress, chart
  docs require `dashboard.trustedProxies` matching the ingress controller’s
  source (else cookies lose `Secure`). Tailscale operator Ingress source
  CIDRs must be measured on the target cluster in the implement PR (same
  class of gap as Verdaccio `trustProxy` / OTS XFF). NetworkPolicy (if on)
  must allow `tailscale-system` → dashboard **9119** for every exposed agent.
- **F11. Delivery pattern.** Day-2 = Argo `features.yaml` helm row(s) +
  secrets directory + TF for namespace / Pocket ID group+client / ConfigMap /
  NetworkPolicy / Homepage. New apps **k3d first**; prod off until enabled
  (ADR-026). Overlay `valueFiles` for per-cluster Ingress host. For a roster,
  prefer **N `features.yaml` rows** or an ApplicationSet roster generator
  modelled on upstream `examples/argocd/hermes-team.yaml`. Implemented as the
  `hermes-roster` ApplicationSet with a git files generator (see Decision 3).
- **F12. Team storage caveat.** Leader `team.sharedVolume` defaults to
  **ReadWriteMany**. Lab default StorageClass `local-path` is **RWO**. Until
  an RWX class exists, set `team.sharedVolume.enabled: false` (roster skill
  ConfigMap still works) or provision RWX (Q10). Per-agent `HERMES_HOME`
  stays RWO.

## Options considered

### Delivery / chart

1. **Community chart `jyje/hermes-agent` 1.23.0 on Argo CD.** **Chosen
   (locked by the owner, 2026-11-07).** Only packaging with first-class team
   protocol, `extraEnvFrom`, OIDC example, and Argo roster examples.
2. **Terraform `helm_release` of the same chart.** **Rejected.** Day-2 apps
   are Argo (ADR-002/003); secrets in TF state are worse than SopsSecret.
3. **bjw-s `app-template` + raw image.** **Rejected for v1** — would
   re-implement team roster/shared PVC and gateway bootstrap.
4. **`ultraworkers/hermes-agent-helm-chart`.** Popular single-tenant chart;
   no leader/member protocol. **Rejected** for a Hermes **team**.
5. **`duyet/hermes-agent` / operators / Cloud-only.** **Rejected** for this
   issue’s self-hosted team goal.

### Team shape

1. **Leader + N members** (`team.enabled`, chart leader/member values).
   **Recommended default** for a lasting roster (one human-facing leader).
2. **Flat collaborating pair** (`values-multi-agent-collab.yaml`). OK for
   two peers; **not** the default once N > 2.
3. **Scale `replicaCount`.** **Impossible** — single-writer `HERMES_HOME`.

### Auth / access

1. **Native OIDC → Pocket ID (public PKCE).** **Chosen.** Matches upstream
   recommendation for a non-loopback dashboard and lab IdP standards
   (ADR-006).
2. **Basic auth on Tailscale only.** Simpler, but shared password, no group
   binding, weaker audit. **Rejected** for v1 while Pocket ID is Healthy.
3. **Nous Portal OAuth.** Ties dashboard login to Nous accounts. **Rejected**
   for lab SSO consistency.
4. **oauth2-proxy sidecar (OTS pattern).** Unnecessary while native OIDC
   works; keep the lab “no proxy in front” default. **Rejected.**

### Storage / database

1. **PVC `HERMES_HOME` only (SQLite + files).** **Chosen.** Matches upstream
   Docker model; no CNPG role/Database CR for v1.
2. **Shared CNPG for sessions.** Not required by upstream gateway; extra
   coupling. **Rejected for v1.**
3. **Garage/S3 for backups of `HERMES_HOME`.** Nice follow-up; not required to
   boot. **Deferred.**

### Namespace

1. **Dedicated `hermes-agent`.** Earlier recommendation for Secret isolation.
   **Not chosen** (owner, 2026-11-07).
2. **`platform-apps`.** **Chosen.** Matches Backstage/Verdaccio/OTS; Reloader
   already watches the ns. Accept ADR-019 review-only Secret isolation.

### LLM provider (v1)

1. **OpenRouter.** **Chosen.** One key in the leader SopsSecret.
2. Anthropic / OpenAI / other — not chosen for v1.

### Primary storage

1. **SQLite on PVC (`HERMES_HOME`).** **Chosen** — only officially supported
   state store in `v0.23.0`.
2. **CNPG / Postgres state.** **Deferred** to
   [ADR-030](ADR-030-hermes-postgres-state-follow-up.md).

## Decision

1. **Chart (locked):** `chartRepo: https://jyje.github.io/hermes-agent-helm`,
   `chart: hermes-agent`, `chartVersion: "1.23.0"`. Image
   `nousresearch/hermes-agent:v0.23.0@sha256:adb7890916de63245523492be8f68f9d2095fecbec4e2a6dab7960381f0fc002`.
2. **Topology:** v1 = **one leader** in namespace **`platform-apps`**. Later =
   leader + 2 members via the same roster directory (no `replicaCount`
   scale-out). Objects `hermes-leader` / `hermes-leader-*` (then
   `hermes-<role>`); `fullnameOverride: hermes-leader`.
3. **GitOps (as implemented):**
   - ApplicationSet **`hermes-roster`**
     (`argocd/bootstrap/hermes-roster-applicationset.yaml`): matrix of a git
     **files** generator over `argocd/apps/hermes-agent/roster/*.yaml` (one
     file per agent; v1 = `leader.yaml`, Application `hermes-leader`, wave
     `"10"`) and a one-element list carrying `profileValues`. Not part of
     `features.yaml`.
   - Values (merged in order): `argocd/apps/hermes-agent/values.yaml`,
     `values-<role>.yaml` (`values-leader.yaml`), then the profile file
     `values-prod.yaml` (default) or `values-k3d.yaml`. The k3d profile
     (`argocd/profiles/k3d/kustomization.yaml`) patches `profileValues` to
     `values-k3d.yaml`; per-profile hosts live there.
   - Homepage: leader dashboard, group **Tools** (Ingress annotations in
     `values-<profile>.yaml`).
4. **Leader workload:** `replicaCount: 1`; persistence **20Gi** `local-path`;
   `terminal.backend: local`; `team.enabled: false` / no sharedVolume in v1;
   dashboard OIDC + Ingress `hermes${ts_suffix}`; API Ingress
   `hermes-api${ts_suffix}` with `apiServer.enabled: true`; Telegram +
   OpenRouter via `extraEnvFrom`; Webapp off.
5. **Secrets (ADR-005 exception):** Terraform `Secret/hermes-leader` in
   `platform-apps` with `OPENROUTER_API_KEY`, `TELEGRAM_BOT_TOKEN`,
   `API_SERVER_KEY` (vars `hermes_openrouter_api_key`,
   `hermes_telegram_bot_token`, `hermes_api_server_key`). k3d:
   `examples/complete/secrets.enc.yaml` `hermes.*`; prod:
   `terraform.enc.tfvars`. Consumed via Helm `extraEnvFrom`. No Git
   `SopsSecret` / no `app-hermes-agent-secrets` features row (same class as
   Verdaccio S3 and GHA runner PAT — per-cluster keys). Public Pocket ID
   client only (client id `hermes`). Reloader annotations.
6. **Terraform** (`hermes_agent_enabled`, `terraform/hermes-agent.tf`):
   ConfigMap **`hermes-config`** (issuer, client id, hosts, URLs) and
   Secret **`hermes-leader`** in `platform-apps`;
   `pocketid_group.hermes_users` (`hermes-users`) / public
   `pocketid_client.hermes` (`terraform/pocketid-oidc.tf`); NetworkPolicy
   `hermes-leader-allow-ingress` to **9119** and **8642**
   (`terraform/network-policies.tf`). No `helm_release`. No TF namespace resource for
   Hermes (shared ns already exists).
7. **Out of scope for v1:** members, Webapp, RWX knowledge volume, DinD,
   Hermes Cloud, Postgres/CNPG state (**ADR-030**).

## Consequences

- v1 is one always-on leader with durable SQLite on a 20Gi PVC. PVC loss wipes
  sessions/memory; keys remain in Terraform-managed Secret (encrypted tfvars /
  `secrets.enc.yaml`).
- Dashboard and API are on Tailscale; dashboard needs Pocket ID
  `hermes-users`. API uses `API_SERVER_KEY` only. Remote peers must use
  `https://hermes-api${ts_suffix}.<tailnet>.ts.net` (prod:
  `https://hermes-api.<tailnet>.ts.net`):
  `hermes peer add <name> --url <that URL> --key <API_SERVER_KEY>`.
  The dashboard host (`hermes${ts_suffix}`, port 9119, OIDC) is the
  wrong origin for `/v1/runs`. The API Ingress is chart
  `extraResources` (second object: Tailscale is one MagicDNS name per
  Ingress; the chart Ingress is a single resource). No OIDC in front of
  8642.
- Telegram is wired in v1 so the bus exists before members; multi-bot handoffs
  wait for roster expansion (experimental upstream).
- `platform-apps` means no runtime Secret isolation from neighbors (ADR-019).
- Reloader annotations work without changing Reloader `namespaces`.
- k3d **and** prod overlays enable Hermes; prove on local k3d before calling
  the implement PR done.
- Postgres/CNPG for conversation state is explicitly **not** forgotten —
  tracked in ADR-030.

## Open questions for the owner

**Closed 2026-11-07** — see
[2026-11-07-hermes-agent-team-design.md](../superpowers/specs/2026-11-07-hermes-agent-team-design.md).
Summary: `platform-apps`; OpenRouter; image v0.23.0; Webapp defer; Telegram;
20Gi PVC; API on; k3d+prod on; leader-only Ingress/OIDC; no RWX; roster =
leader now → leader+2 later; ApplicationSet `hermes-roster` (git files
generator); SQLite only (Postgres = ADR-030).

## Implement checklist (not this PR)

- [x] ADR-029 + TODO link; design spec; ADR-030 Deferred
- [ ] TF: flag, ConfigMap `hermes-config`, Pocket ID group+public client
      `hermes`, NetworkPolicy (9119 + 8642) in `platform-apps`
- [ ] ApplicationSet `hermes-roster` + `roster/leader.yaml` + `values*.yaml`
      (chart `1.23.0`, image override); k3d profile patch + prod default
- [ ] TF `Secret/hermes-leader` (OpenRouter, Telegram, `API_SERVER_KEY`) +
      `examples/complete/secrets.enc.yaml` `hermes.*` / prod tfvars
- [ ] Homepage block for leader dashboard (Tools)
- [ ] Wire `examples/complete` flag / secrets
- [ ] **k3d proof** (`just k3d-up` → `examples/complete`): Healthy, OIDC,
      API key gate, Telegram + OpenRouter smoke, `hermes doctor`,
      `trustedProxies`
- [ ] Document secret rotation (edit encrypted tfvars / `secrets.enc.yaml` →
      apply → Reloader/bounce)

## Verification (docs PR)

- [x] ADR exists as next number after ADR-028
- [x] Chart locked: `jyje/hermes-agent-helm` `1.23.0`
- [x] Covers auth, storage (SQLite/PVC), secrets, deployment; Q1–Q11 locked
- [x] `TODO.md` links to this ADR
- [x] Follow-up ADR-030 for Postgres/CNPG
- [x] Design spec written
