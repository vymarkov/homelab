# ADR-047: LiteLLM as the LLM gateway with free-tier routing

- Status: Accepted (owner, 2026-12-16)
- Date: 2026-12-08
- Deciders: owner
- Related:
  - Local POC files: [Local POC files](#local-poc-files) below
  - [ADR-002](ADR-002-argocd-gitops-minimal-terraform.md),
    [ADR-003](ADR-003-two-command-platform-bootstrap.md)
    (day-2 apps are Argo CD rows; deploy LiteLLM via Argo CD)
  - [ADR-005](ADR-005-sops-in-cluster.md) (encrypted `SopsSecret` files;
    superseded by ADR-052 after release N+1)
  - [ADR-052](ADR-052-eso-sops-provider.md) (ESO + eso-sops-provider is the
    default app Secret path; Reloader still watches the materialised Secret)
  - [ADR-015](ADR-015-stakater-reloader.md) (Reloader annotations)
  - [ADR-019](ADR-019-shared-platform-namespaces.md) (`platform-apps`)
  - [ADR-029](ADR-029-hermes-agent.md) (Hermes consumes the LiteLLM MCP
    gateway)

## Context

The parent issue asks for an LLM gateway in the homelab that routes client requests
through a chain of free-tier providers, with paid models as a tail. The goal is
to minimise cost while keeping a usable set of models for coding agents and
other homelab consumers.

The homelab runs on Hetzner Cloud nodes connected via Tailscale; all access is
tailnet-only. LiteLLM's proxy is chosen because it supports load balancing,
rate-limit-aware routing, fallback chains and per-deployment limits in a single
config file ([docs](https://docs.litellm.ai/docs/routing)).

### Findings (checked 2026-12-08)

Research was performed on the issue thread; the research comment is the sole
source for all provider facts, limits, ToS notes and LiteLLM config keys.
Every number, model name and config key below is copied from that comment with
its source link. Items marked "unverified" are kept as such.
Z.ai (Zhipu) was checked separately on 2026-12-09 against the official
pricing page and added as D12; its row in the provider table cites that page.

**Edition (checked 2026-12-10).** The lab runs the **open-source** LiteLLM
proxy, with no `LITELLM_LICENSE`. Per the
[enterprise page](https://docs.litellm.ai/docs/enterprise), the open-source
tier includes the MCP gateway, "Budgets and rate limits" and the Admin UI.
Enterprise-only, or limited without a licence:

- **Admin UI SSO** (including a generic OIDC provider): "free for up to 5
  users. Beyond that, an enterprise license is required"
  ([admin UI SSO](https://docs.litellm.ai/docs/proxy/admin_ui_sso)).
- **Per-model budgets** (`model_max_budget`, which uses `budget_limit`) need an
  Enterprise license ([users](https://docs.litellm.ai/docs/proxy/users)). In
  open source, budgets are set globally or per key/team with `max_budget`
  (`budget_duration`), and every budget needs the database.

The local POC (files in [Local POC files](#local-poc-files), LiteLLM 1.113.0, image
`ghcr.io/berriai/litellm:main-stable`, no licence) ran the MCP gateway with
`allowed_tools`, the Admin UI, and `rpd` enforcement in pre-call checks.
The official Helm chart is `litellm` from OCI
`oci://ghcr.io/berriai/litellm/chart`
([Helm deploy](https://docs.litellm.ai/docs/proxy/deploy/helm)).

### Currency check (2026-12-21)

Checked against current `master` and the live k3d sandbox:

- [ADR-052](ADR-052-eso-sops-provider.md) is Accepted (owner, 2026-12-20).
  `examples/complete` already sets `sops_secrets_operator_enabled = false`
  and the ESO flags on. The live sandbox ApplicationSet uses
  `secretsBackend: eso`, 20 `ExternalSecret`s, and no `SopsSecret` CRs.
  New LiteLLM Secrets follow that ESO path. Encrypted `SopsSecret` files
  stay the source material. Reloader still watches the materialised Secret
  (ADR-052 D10). sops-secrets-operator stays installed only until ADR-052
  release N+1.
- No LiteLLM Application or Ingress exists on the sandbox. Live Hermes
  points `mcp_servers.litellm` at the workstation gateway
  (`examples/complete` `hermes_mcp_gateway_url`), which answered
  `/health/liveliness` on 2026-12-21. Cluster LiteLLM (D1) is still
  unimplemented.
- Live sandbox Tailscale suffix is `-homelab-sandbox-105`, not `-101`.
  Ingress hosts use `litellm-<env>`, never a frozen worker suffix.
- npm `@hexsleeves/tailscale-mcp-server@1.3.4` and `argocd-mcp@0.9.0` are
  still the current published versions. GHCR
  `ghcr.io/hexsleeves/tailscale-mcp-server` still returns `denied`.
- OpenRouter MCP remains `https://mcp.openrouter.ai/mcp` and accepts an
  OpenRouter API key as a Bearer token
  ([mcp.md](https://openrouter.ai/mcp.md), checked 2026-12-21).
- LiteLLM still documents `allowed_tools`, `/mcp`, `/mcp-rest/tools/list`,
  generic OIDC with `GENERIC_USER_ID_ATTRIBUTE=sub`, and `PROXY_ADMIN_ID`
  ([MCP permissions](https://docs.litellm.ai/docs/mcp_control),
  [SSO](https://docs.litellm.ai/docs/proxy/admin_ui_sso),
  [SSO permissions](https://docs.litellm.ai/docs/proxy/access_management/sso_permissions),
  checked 2026-12-21). Sandbox Argo CD still has `cursor-mcp` as
  `role:readonly`. `platform-apps` is still on Reloader's namespace list.

## Options considered

1. **Which providers to include.**
   - **A: the five free providers decided below** (Groq, Cloudflare Workers AI,
     Gemini API free tier, OpenRouter `:free`, and Z.ai from the D12 amendment).
     Cost: limited model variety; OpenRouter `:free` models change frequently.
   - B: add Mistral, Cerebras, Together, Hugging Face. **Rejected** — no usable
     free tier (Mistral Free → HTTP 402; Cerebras is a time-bounded trial;
     Together requires a $15 deposit; Hugging Face free users get $0 credits
     from 2026-10).
   - C: add NVIDIA NIM and SambaNova at start. **Rejected** — NVIDIA NIM trial
     ToS says "not in production"; SambaNova free tier is only 20 RPD. May be
     added later to the shared `free` group.

2. **Private vs. public free groups.**
   - A: two groups (`free-private-*` and `free-public-*`) to separate providers
     that may train on prompts from those that do not. Cost: more config.
   - **B: ONE shared model group for all clients** (owner, decision below).
     Consequence: sensitive prompts may reach providers that train on input
     (Gemini free outside EEA, NVIDIA/Liquid/Stealth via OpenRouter). Clients
     that handle sensitive data should use a paid model directly.

3. **Paid models in the fallback chain.**
   - **A: paid models at the END of the fallback chain (after all free
     deployments), as explicit model names chosen by the client. Cost: slightly
     more complex config. Chosen (owner, D7).**
   - B: no paid fallback; requests fail when free quotas are exhausted. Rejected by owner (D7).

4. **Redis-compatible store at start.**
   - A: single LiteLLM replica, no Redis. Cost: rate-limit counters and
     cooldown state are per-pod (lost on restart).
   - B: a Redis-compatible store from day one. Cost: an extra component.
     Use **Valkey** (ADR-028 already runs Valkey 8.1.11 for OneTimeSecret via a
     `redis://` URL): LiteLLM's `redis_*` settings talk RESP to any
     Redis-compatible server, and the commands used here (rate-limit counters,
     cooldown keys) are vanilla Redis 7.2 — no proprietary modules. Upstream
     tests against real Redis, so Valkey is compatible-but-untested upstream.
   - **Decision: A.** Add Valkey before scaling to more replicas (shared rate-limit
     counters and cooldowns).

5. **GitHub Copilot as a backend.**
   - A: include `github_copilot/` in LiteLLM. **Rejected** — not free; ToS is
     unclear; LiteLLM impersonates VS Code headers; risk of account suspension
     (secondary evidence: a user was suspended for non-interactive CLI
     activity).
   - B: exclude. **Chosen.**

6. **GitHub Models.**
   - Retired 2026-07-30 ([docs](https://docs.github.com/en/github-models),
     [changelog](https://blog.github.com/changelog/2026-07-30-github-models-is-now-retired/)).
     No option to consider.

## Decision

### Owner decisions (recorded 2026-12-08, attributed to "owner")

| # | Decision | Details |
|---|---|---|
| D1 | Deployment | LiteLLM is deployed **only in Kubernetes via Argo CD** (tailnet-only access). |
| D2 | Free providers in the chain | **Groq** (Zero Data Retention enabled, key never shared), **Cloudflare Workers AI**, **Gemini API free tier** (RPM/TPM unset, D16), **OpenRouter `:free` models**. Z.ai added later — see D12. |
| D3 | GitHub Copilot | **NOT used** as a backend. |
| D4 | GitHub Models | **Retired** (2026-07-30); do not reference as an option. |
| D5 | OpenRouter credits | Buy OpenRouter credits once for **$10** to unlock **1000 free requests/day** instead of 50. **Amendment (owner, 2026-12-16):** the $10 credit is purchased. |
| D6 | Model groups | **ONE shared model group** for all clients (no private/public split). Note in Consequences that Gemini free and some OpenRouter providers may train on prompts; sensitive prompts should use a paid model directly. |
| D7 | Paid models | Paid models **ARE added at the END of the fallback chain** (after all free deployments). **Amendment (owner, 2026-12-10):** the paid tail is **DeepSeek V4.1 Flash on [Entrim](https://entrim.ai/ai-models/deepseek)** (`deepseek-ai/DeepSeek-V4.1-Flash-1017`, 1M context), called through LiteLLM's OpenAI-compatible provider (`openai/`, `api_base: https://api.entrim.ai/v1`). The spend cap is **$10 per 30 days** (`max_budget: 10`, `budget_duration: 30d`; open source, see Findings). It was chosen over the same model on OpenRouter (about 4× cheaper) because Entrim runs inference in the EU (Slovenia), does not store prompts after completion and does not train on them ([data privacy](https://entrim.ai/data-privacy/), checked 2026-12-10). **Amendment (owner, 2026-12-16):** the test plan uses the current $10 trial credit before it expires (~2026-12-24); the owner tops up Entrim if testing is not finished before expiry. **Owner (2026-12-16):** the Entrim trial credit is spent before it expires; the owner tops up Entrim if the paid tail is still needed. |
| D8 | Replicas / Redis | Start with a **single LiteLLM replica without Redis**; add **Valkey** (Redis-compatible, per option 4) before scaling to more replicas (shared rate-limit counters and cooldowns). |
| D9 | Rejected providers | Mistral, Cerebras, Together, Hugging Face — **considered, no usable free tier**. NVIDIA NIM and SambaNova — **not used at start**. |
| D10 | Follow-up | Quota monitoring and quarterly review of free lists → tracked as a follow-up issue in this repository. |
| D11 | Admin UI | Enable the LiteLLM Admin UI (`/ui`) from day one: it needs a master key and a connected **database** (PostgreSQL via CNPG; one URI in one Secret key). Sign-in uses `UI_USERNAME`/`UI_PASSWORD` (fallback: the master key itself as password); after creating per-user `proxy_admin` accounts, set `disable_env_credential_login: true`. To turn the UI off entirely, set the env var `DISABLE_ADMIN_UI=True` ([admin UI quickstart](https://docs.litellm.ai/docs/proxy/ui), checked 2026-12-09). |
| D12 | Z.ai (Zhipu) added | **Z.ai added to the free chain** (amendment, owner, 2026-12-09): `glm-4.7-flash` and `glm-4.5-flash` are listed at **$0** on the official pricing page (checked 2026-11-23) — genuinely free models, not trial credits. Numeric rate limits are **not officially published** (third-party reports ~1 RPS; **unverified**). LiteLLM prefix `zai/`. China-based provider: data retention/training terms **unverified** — treat prompts like other free providers (see Consequences). |
| D13 | MCP gateway | LiteLLM also aggregates upstream MCP servers behind one `/mcp` endpoint for all agent CLIs (config key `mcp_servers`). Upstreams at start: **Tailscale, ArgoCD and OpenRouter** (amendment, owner, 2026-12-16; verified in the local POC, see [Local POC files](#local-poc-files)). GitHub work uses the `gh` CLI directly, not an MCP upstream; Homepage MCP is not an upstream. **Tailscale MCP** runs `@hexsleeves/tailscale-mcp-server@1.3.4` on `node:22-alpine`, uses the Tailscale API key from the POC `.env`, sets `TAILSCALE_ALLOWED_TOOL_RISK=admin`, and LiteLLM restricts it with `allowed_tools: [list_devices, device_action]`. **ArgoCD MCP** runs pinned `argocd-mcp@0.9.0` on `node:22-alpine` (`http --stateless`), authenticates to sandbox Argo CD with the read-only `cursor-mcp` account/token (never a production token from the POC `.env`), and requires its own inbound `MCP_AUTH_TOKEN`. **OpenRouter MCP** uses `https://mcp.openrouter.ai/mcp` with the OpenRouter API key as a Bearer token (OAuth is the interactive-client path; MCP OAuth keys expire after 7 days). **Amendment (owner, 2026-12-30):** OpenRouter MCP is removed from the default `mcp_servers`. LiteLLM lists upstreams one after another, and this one added about 1.5–3 s to `/mcp-rest/tools/list`. `OPENROUTER_API_KEY` stays for the `free` model group. A consumer that wants the server back adds the `openrouter_mcp` entry in its own values overlay (Helm merges maps, so an overlay can add an entry but cannot remove one). |
| D14 | Namespace, chart, Reloader | Namespace **`platform-apps`** (ADR-019; owner, 2026-12-10). Run the [shared-namespace checklist](../agents/shared-namespaces.md) in the implementation PR. Deploy with the official OCI chart `oci://ghcr.io/berriai/litellm/chart` (`litellm`), with the chart version and image tag pinned (never `main-stable`). Per ADR-015, the Deployment metadata carries Reloader annotations listing **every** Secret it reads (the LiteLLM Secret materialised by ESO from the encrypted `SopsSecret` files, ADR-052: provider keys, `LITELLM_MASTER_KEY`, `DATABASE_URL`, UI and MCP credentials) and every ConfigMap it reads (the rendered `config.yaml`). Exact names are fixed in the implementation PR. `platform-apps` is already watched by Reloader. |
| D15 | Admin UI login | **Pocket ID OIDC** for the Admin UI (owner, 2026-12-10), using LiteLLM's generic SSO provider (`GENERIC_CLIENT_ID`, `GENERIC_CLIENT_SECRET` and the `GENERIC_*_ENDPOINT` URLs, `GENERIC_SCOPE="openid profile email"`, `GENERIC_USER_ID_ATTRIBUTE="sub"`; [admin UI SSO](https://docs.litellm.ai/docs/proxy/admin_ui_sso), checked 2026-12-10). It is free in open source for up to **5 users** (see Findings). Terraform Layer 3 (`terraform/pocketid-oidc.tf`) creates a dedicated group **`litellm-admins`** and client **`litellm`**. The callback is `{litellm URL}/sso/callback` over HTTPS, and `PROXY_BASE_URL` must match it exactly. The group, client, TF-seeded Secret and outputs are gated on `var.pocketid_oidc_enabled && var.litellm_enabled` (issue #109), and the group `depends_on` the seed group (ADR-006). LiteLLM syncs at wave **≥ 10**, after Pocket ID is Healthy. `ui_access_mode: admin_only` limits the UI to admin roles. Until SSO works, the bootstrap login of D11 stays in place; after it works, set `disable_env_credential_login: true`. **Amendment (owner, 2026-12-16):** admin role mapping is `PROXY_ADMIN_ID` set to the owner's Pocket ID `sub`; the Pocket ID client gates sign-in with `allowed_user_groups = [litellm-admins]`, so non-members are refused. Group membership is managed in Pocket ID (UI or API), not in Terraform. A new Tailscale Ingress for LiteLLM on the k3d sandbox (`litellm-<env>.<tailnet>.ts.net`) is allowed after checking the certificate budget in [docs/agents/tailscale-certificates.md](../agents/tailscale-certificates.md); keep the Ingress after testing. |
| D16 | Gemini rate limits | **RPM and TPM for `gemini-3.8-flash` stay unset** (owner, 2026-12-11); only `rpd: 20` is set (Google's 429, 2026-12-10). Gemini answers 429 at its real limit; LiteLLM cools it down and retries the next deployment (`num_retries`). Revisit with the quota-monitoring follow-up. |

### Provider table (free models, limits, ToS/proxy note, LiteLLM prefix, source)

Sources: the provider links in each row for the original four providers;
the Z.ai row is checked 2026-12-09 against the official z.ai pricing page.

| Provider | Free models (examples) | Limits (free) | ToS / proxy note | LiteLLM prefix | Source |
|---|---|---|---|---|---|
| **OpenRouter `:free`** | `nvidia/nemotron-3-ultra-550b-a55b:free` (not used: NVIDIA may train on prompts), `google/gemma-4-31b-it:free`, `openrouter/free` (router; the only one in the chain) | 20 RPM; **50 RPD** (< $10 credits) or **1000 RPD** (≥ $10) | For personal use ok; **resale and multi-account bypass prohibited** ([ToS](https://openrouter.ai/terms)); some providers may train on prompts ([logging](https://openrouter.ai/docs/guides/privacy/logging)) | `openrouter/` | [API models](https://openrouter.ai/api/v1/models) · [limits](https://openrouter.ai/docs/api-reference/limits) · [FAQ](https://openrouter.ai/docs/faq) |
| **Google AI Studio (Gemini API)** | `gemini-3.8-flash`, `gemini-3.5-flash-lite`, `gemini-3.1-flash-lite`, `gemini-3-flash-preview`, `gemini-2.5-flash-lite`, `gemini-4-hydrogen`, Gemma 4 | `gemini-3.8-flash`: **20 RPD** (Google's 429 `quotaValue`, 2026-12-10); other RPM/RPD/TPM — **unverified** (only visible in AI Studio) | Free-tier content may be used to improve Google products (except EEA/UK/CH) ([terms](https://ai.google.dev/gemini-api/terms)); "professional or business purposes, not consumer use" — personal gateway applicability **unverified** | `gemini/` | [pricing](https://ai.google.dev/gemini-api/docs/pricing) · [rate-limits](https://ai.google.dev/gemini-api/docs/rate-limits) · [terms](https://ai.google.dev/gemini-api/terms) |
| **Groq** | `openai/gpt-oss-120b`, `openai/gpt-oss-20b`, `qwen/qwen3.8-27b`, whisper | gpt-oss-120b/20b: 30 RPM / 1K RPD / 8K TPM / 200K TPD; qwen3.8-27b: 30 RPM / 1K RPD / 8K TPM / 200K TPD | "may not resell or lease access" — personal use ok ([Services Agreement](https://console.groq.com/docs/legal/services-agreement/)); **Zero Data Retention** recommended in Data Controls | `groq/` | [rate-limits](https://console.groq.com/docs/rate-limits) · [Billing FAQ](https://console.groq.com/docs/billing-faqs) · [Your Data](https://console.groq.com/docs/your-data) · [Services Agreement](https://console.groq.com/docs/legal/services-agreement/) |
| **Cloudflare Workers AI** | `@cf/meta/llama-3.3-70b-instruct-fp8-fast`, `@cf/meta/llama-3.1-8b-instruct-fp8-fast`, `@cf/qwen/qwen3-30b-a3b-fp8` | 10 000 neurons/day; text-gen 300 RPM | Zero data retention; no training ([data usage](https://developers.cloudflare.com/workers-ai/platform/data-usage/)); no explicit proxy prohibition found (ToS not fully read — **unverified**) | `cloudflare/` | [pricing](https://developers.cloudflare.com/workers-ai/platform/pricing/) · [limits](https://developers.cloudflare.com/workers-ai/platform/limits/) · [data usage](https://developers.cloudflare.com/workers-ai/platform/data-usage/) |
| **Z.ai (Zhipu)** | `glm-4.7-flash`, `glm-4.5-flash`, `glm-4.6v-flash` (vision) | **Unverified** — official docs publish no numeric RPM/RPD for the free models (third-party reports ~1 RPS / ~1000 RPD) | China-based provider; data retention / training terms **unverified** (check before sending sensitive prompts); $0 pricing is not guaranteed long-term | `zai/` | [pricing](https://docs.z.ai/guides/overview/pricing) |

### Getting API keys (checked 2026-12-09)

- **Groq** → `GROQ_API_KEY`: [console.groq.com/keys](https://console.groq.com/keys)
  → API Keys → Create API Key. Enable **Zero Data Retention** in Data Controls
  before use (D2).
- **Cloudflare Workers AI** → `CLOUDFLARE_API_KEY` + `CLOUDFLARE_ACCOUNT_ID`:
  dashboard → Workers AI → **Use REST API** → Create a Workers AI API Token
  (needs Workers AI Read + Edit permissions), copy the token and the
  Account ID ([docs](https://developers.cloudflare.com/workers-ai/get-started/rest-api/)).
- **Gemini API** → `GEMINI_API_KEY`: [aistudio.google.com/apikey](https://aistudio.google.com/apikey)
  → Create API key. Free tier; no billing required.
- **OpenRouter** → `OPENROUTER_API_KEY`: [openrouter.ai/keys](https://openrouter.ai/keys)
  → Create Key. A one-time $10 credit purchase raises `:free` from 50 to
  1000 RPD (D5).
- **Z.ai** → `ZAI_API_KEY`: sign up at [z.ai](https://z.ai), then the
  [API keys console](https://z.ai/manage-apikey/apikey-list) → create a key.
  Free GLM-Flash models are $0 (D12); whether signup requires a payment
  method — **unverified**.
- **Entrim** (paid tail, D7) → `ENTRIM_API_KEY`: sign up at
  [entrim.ai](https://entrim.ai/) and create an API key. New users get $10 of
  free credits on one prepaid key. The credit expires 14 days after it is
  granted (owner's account, 2026-12-10). The minimum top-up and the
  serverless rate limits are **unverified** (the site's FAQ answers were
  not readable).

All keys reach the workload as env vars from the LiteLLM Secret
(ESO + eso-sops-provider, ADR-052; encrypted `SopsSecret` files are the
source) and are never committed (see Config notes).

### `config.yaml` example

One shared model group (`free`) with all free deployments, then the paid
Entrim group (`paid`, D7) as the fallback under a proxy-wide budget cap.
Based on the research comment; all `rpm`/`rpd` values copied from the
provider-specific sections above.

```yaml
model_list:
  # ============ free: Groq 120B -> Cloudflare 70B -> Gemini -> Z.ai GLM-Flash -> OpenRouter :free ============
  - model_name: free
    litellm_params:
      model: groq/openai/gpt-oss-120b
      api_key: os.environ/GROQ_API_KEY
      rpm: 30
      tpm: 8000
      rpd: 1000
      tpd: 200000
      order: 1
  - model_name: free
    litellm_params:
      model: cloudflare/@cf/meta/llama-3.3-70b-instruct-fp8-fast
      api_key: os.environ/CLOUDFLARE_API_KEY
      # CLOUDFLARE_ACCOUNT_ID from env
      rpm: 300
      order: 2
  - model_name: free
    litellm_params:
      model: gemini/gemini-3.8-flash
      api_key: os.environ/GEMINI_API_KEY
      rpd: 20          # free tier, from Google's 429 quotaValue (2026-12-10)
      # rpm / tpm: intentionally unset (D16); 429 falls through via num_retries
      # daily_reset_time: "08:00"   # Pacific midnight = 08:00 UTC in winter
      order: 3
  - model_name: free
    litellm_params:
      model: zai/glm-4.7-flash
      api_key: os.environ/ZAI_API_KEY
      # rpm / rpd: NOT CONFIRMED (Z.ai does not publish numeric limits for free models)
      order: 4
  - model_name: free
    litellm_params:
      model: openrouter/openrouter/free
      api_key: os.environ/OPENROUTER_API_KEY
      rpm: 20
      rpd: 1000        # 50 if purchased credits < $10; limit is SHARED across ALL :free
      order: 5

  # ============ PAID tail (D7): DeepSeek V4.1 Flash on Entrim ============
  - model_name: paid
    litellm_params:
      model: openai/deepseek-ai/DeepSeek-V4.1-Flash-1017
      api_base: https://api.entrim.ai/v1
      api_key: os.environ/ENTRIM_API_KEY
    model_info:
      # LiteLLM has no price for this custom model; without these, spend is
      # logged as $0 and max_budget never triggers. Entrim pricing 2026-12-10.
      input_cost_per_token: 0.0000002    # $0.20 / 1M
      output_cost_per_token: 0.0000006   # $0.60 / 1M

litellm_settings:
  # Each retry picks another healthy deployment of the "free" group, so this
  # must be >= (deployments in the group - 1). With 2, the third failing
  # provider returns 429 to the client while later providers stay unused
  # (seen in the local POC, 2026-12-10).
  num_retries: 5
  request_timeout: 60
  fallbacks:
    - {"free": ["paid"]}   # only after every free deployment failed
  max_budget: 10           # USD, proxy-wide (free deployments cost $0)
  budget_duration: 30d

router_settings:
  routing_strategy: simple-shuffle        # recommended by LiteLLM docs
  enable_pre_call_checks: true            # context window filter
  optional_pre_call_checks:
    - enforce_model_rate_limits           # rpm/rpd = hard, tpm/tpd = best-effort
  allowed_fails: 3
  cooldown_time: 60                       # default on 429 = 5s; extended to 60s
  # --- Valkey: needed when replicas > 1 (shared rate-limit state and cooldown) ---
  # Valkey (Redis-compatible) behind LiteLLM's redis_* settings; env names stay
  # REDIS_* because those are upstream's setting names.
  # redis_host: os.environ/REDIS_HOST
  # redis_port: 6379
  # redis_password: os.environ/REDIS_PASSWORD

general_settings:
  master_key: os.environ/LITELLM_MASTER_KEY
  # Admin UI at <proxy_base_url>/ui — requires master key AND a connected
  # database (quota-monitoring follow-up: spend logs, usage stats).
  database_url: os.environ/DATABASE_URL
  # UI_USERNAME / UI_PASSWORD from env (default user "admin"; if UI_PASSWORD
  # is unset, the master key itself works as the password). Set
  # disable_env_credential_login: true after creating per-user proxy_admin
  # accounts. Env var DISABLE_ADMIN_UI=True turns the UI off entirely.

# MCP Gateway upstreams (D13) — agents connect once to /mcp; LiteLLM aggregates
# these servers. Secrets stay in env (os.environ references only).
mcp_servers:
  tailscale_mcp:
    url: "http://tailscale-mcp:3001/mcp"
    transport: "http"
    auth_type: "bearer_token"
    auth_value: os.environ/TAILSCALE_MCP_BEARER_TOKEN
    allow_all_keys: true
    # HexSleeves MCP SDK rejects non-localhost Host headers (403 Invalid Host);
    # its own MCP_ALLOWED_HOSTS check runs after this SDK layer.
    static_headers:
      Host: "localhost"
    allowed_tools:        # LiteLLM-side filter, not an authorization boundary
      - list_devices
      - device_action
  argocd_mcp:
    url: "http://argocd-mcp:3000/mcp"
    transport: "http"
    auth_type: "bearer_token"
    auth_value: os.environ/ARGOCD_MCP_INBOUND_TOKEN
    allow_all_keys: true
  openrouter_mcp:
    url: "https://mcp.openrouter.ai/mcp"
    transport: "http"
    auth_type: "bearer_token"
    auth_value: os.environ/OPENROUTER_API_KEY
    allow_all_keys: true
```

Config notes:
- `os.environ/…` for `api_key` is a confirmed pattern in LiteLLM docs; in k8s
  the keys reach the pod as env vars from the LiteLLM Secret (ADR-052).
- OpenRouter `:free` daily limit is account-wide (FAQ: "Making additional
  accounts or API keys will not affect your rate limits"). The $10 credit
  purchase (≈ $10.80 with 5.5% fee; purchased, owner, 2026-12-16) raises the
  ceiling from 50 to 1000 RPD.
- Per-account quotas and OpenRouter mid-stream errors: see Consequences.
- **Admin UI needs a database.** The UI at `<proxy_base_url>/ui` requires a
  master key and a connected DB ([quickstart](https://docs.litellm.ai/docs/proxy/ui),
  checked 2026-12-09) — spend logs and usage stats persist in PostgreSQL
  (`general_settings.database_url`). The DB URI arrives as one full URI in one
  Secret key (ADR-052); it is not a split host/user/password
  config. The default `UI_USERNAME`/`UI_PASSWORD` env login (or the master key
  as password) is a shared cleartext credential — acceptable on tailnet-only
  access for bootstrap; create per-user `proxy_admin` accounts and set
  `disable_env_credential_login: true` after. `DISABLE_ADMIN_UI=True` env var
  disables the UI entirely if needed.

### Local POC files

Sanitized copies of the local POC (`docker-compose.yml` and `litellm_config.yaml`)
that ran the MCP gateway and the Entrim ordering described above. The
`litellm_config.yaml` here is the POC version; the cluster example above stays
as written. Secrets come from `.env` only, never from these files.

`docker-compose.yml`:

```yaml
services:
  litellm:
    image: ghcr.io/berriai/litellm:main-stable
    ports:
      - "4000:4000"
    volumes:
      - ./litellm_config.yaml:/app/config.yaml:ro
    command:
      - --config=/app/config.yaml
      - --host=0.0.0.0
      - --port=4000
    env_file:
      - path: .env
        required: true
    depends_on:
      db:
        condition: service_healthy
    healthcheck:
      test:
        [
          "CMD",
          "python",
          "-c",
          "import urllib.request; urllib.request.urlopen('http://127.0.0.1:4000/health/liveliness')",
        ]
      interval: 5s
      timeout: 5s
      retries: 12
      start_period: 15s
  # Postgres for the Admin UI / spend logs (POC only; ADR-047 deploys via CNPG).
  db:
    image: postgres:16-alpine
    environment:
      POSTGRES_USER: ${POSTGRES_USER:-litellm}
      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD:-litellm}
      POSTGRES_DB: ${POSTGRES_DB:-litellm}
    volumes:
      - litellm_db:/var/lib/postgresql/data
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U ${POSTGRES_USER:-litellm} -d ${POSTGRES_DB:-litellm}"]
      interval: 5s
      timeout: 5s
      retries: 12
  # ArgoCD MCP upstream for the LiteLLM MCP Gateway (single shared /mcp endpoint
  # for all agent CLIs). Runs the pinned npm package in stateless HTTP mode.
  # Read-only at the MCP layer (the cursor-mcp Argo account is role:readonly too).
  # Inbound calls require MCP_AUTH_TOKEN; LiteLLM sends it as a bearer token.
  # Not published to the host — reachable only on the compose network.
  argocd-mcp:
    image: node:22-alpine
    command:
      - sh
      - -c
      - exec npx -y argocd-mcp@0.9.0 http --stateless --bind-address 0.0.0.0 --port 3000 --allowed-host-header argocd-mcp
    environment:
      ARGOCD_BASE_URL: ${ARGOCD_BASE_URL:?ARGOCD_BASE_URL is required}
      ARGOCD_API_TOKEN: ${ARGOCD_API_TOKEN:?ARGOCD_API_TOKEN is required}
      MCP_READ_ONLY: "true"
      MCP_BIND_ADDRESS: "0.0.0.0"
      MCP_AUTH_TOKEN: ${ARGOCD_MCP_INBOUND_TOKEN:?ARGOCD_MCP_INBOUND_TOKEN is required}
    restart: unless-stopped

  # Tailscale MCP upstream (HexSleeves HTTP mode).
  # LiteLLM `allowed_tools` exposes only list_devices + device_action.
  # Requires TAILSCALE_API_KEY and TAILSCALE_ALLOWED_TOOL_RISK=admin.
  tailscale-mcp:
    # GHCR image returns `denied` (unpublished) — run the npm package via npx instead.
    image: node:22-alpine
    command:
      - sh
      - -c
      - exec npx -y @hexsleeves/tailscale-mcp-server@1.3.4 --http --host 0.0.0.0 --port 3001
    environment:
      TAILSCALE_API_KEY: ${TAILSCALE_API_KEY:-}
      TAILSCALE_TAILNET: ${TAILSCALE_TAILNET:--}
      TAILSCALE_ALLOWED_TOOL_RISK: ${TAILSCALE_ALLOWED_TOOL_RISK:-admin}
      MCP_TRANSPORT: http
      MCP_HTTP_BEARER_TOKEN: ${TAILSCALE_MCP_BEARER_TOKEN:-}
      MCP_HTTP_BIND_HOST: "0.0.0.0"
      MCP_HTTP_PORT: "3001"
      MCP_ALLOWED_HOSTS: "tailscale-mcp,localhost,127.0.0.1"
    restart: unless-stopped

volumes:
  litellm_db:
```

`litellm_config.yaml`:

```yaml
# Local POC — ADR-047 "free" group with Entrim trial credit FIRST
# (Entrim → Cloudflare → OpenRouter → Groq → Z.ai → Gemini): the $10 credit
# expires 14 days after grant, so spend it before falling back to free tiers.

model_list:
  - model_name: free
    litellm_params:
      model: cloudflare/@cf/meta/llama-3.3-70b-instruct-fp8-fast
      api_key: os.environ/CLOUDFLARE_API_KEY
      # CLOUDFLARE_ACCOUNT_ID from env
      rpm: 300
      order: 3
  - model_name: free
    litellm_params:
      model: openrouter/openrouter/free
      api_key: os.environ/OPENROUTER_API_KEY
      rpm: 20
      rpd: 50          # POC-era ceiling before the D5 $10 purchase; cluster config uses 1000
      order: 4
  - model_name: free
    litellm_params:
      model: groq/openai/gpt-oss-120b
      api_key: os.environ/GROQ_API_KEY
      rpm: 30
      tpm: 8000
      rpd: 1000
      tpd: 200000
      order: 5
  - model_name: free
    litellm_params:
      model: zai/glm-4.7-flash
      api_key: os.environ/ZAI_API_KEY
      # rpm / rpd: NOT CONFIRMED (Z.ai does not publish numeric limits for free models)
      order: 6
  - model_name: free
    litellm_params:
      model: gemini/gemini-3.8-flash
      api_key: os.environ/GEMINI_API_KEY
      # rpd: 20 — free tier limit for gemini-3.8-flash (Google 429, 2026-12-10).
      # rpm / tpm: intentionally unset (D16); 429 falls through via num_retries
      rpd: 20
      order: 7
  # Entrim (EU/Slovenia, E3M d.o.o.) — $10 trial credit on one prepaid key,
  # NOT an unlimited free tier: $0.10/$0.35 per 1M in/out (GLM-5.3-Flash),
  # $0.20/$0.60 (DeepSeek-V4.1-Flash-1017), 1M context both. Credit expires
  # 14 days after grant, so these deployments go FIRST to spend it before
  # expiry; once spent they 402 and the chain falls through to the free
  # providers below (cooldown keeps the dead deployments out of rotation).
  # Standard models only — the *-Uncensored abliterated variants are not added.
  - model_name: free
    litellm_params:
      model: openai/zai-org/GLM-5.3-Flash
      api_base: https://api.entrim.ai/v1
      api_key: os.environ/ENTRIM_API_KEY
      order: 1
  - model_name: free
    litellm_params:
      model: openai/deepseek-ai/DeepSeek-V4.1-Flash-1017
      api_base: https://api.entrim.ai/v1
      api_key: os.environ/ENTRIM_API_KEY
      order: 2

litellm_settings:
  # Each retry picks the next healthy deployment in the "free" group, so this
  # must be >= deployments in the group (7); with 1, the 2nd failure ends in 429.
  num_retries: 7
  request_timeout: 120

router_settings:
  routing_strategy: simple-shuffle
  enable_pre_call_checks: true
  allowed_fails: 2
  cooldown_time: 30

general_settings:
  master_key: os.environ/LITELLM_MASTER_KEY
  # Admin UI at <proxy_base_url>/ui — requires master key AND a connected
  # database (spend logs / usage stats persist in Postgres).
  database_url: os.environ/DATABASE_URL

# MCP Gateway upstreams — all agent CLIs (OpenCode, Claude Code, Codex, Cursor)
# connect once to http://localhost:4000/mcp and LiteLLM aggregates these servers
# (tool names are prefixed with the server alias, e.g. argocd_mcp-*).
# Secrets stay in .env (os.environ references only, never literals here).
mcp_servers:
  argocd_mcp:
    url: "http://argocd-mcp:3000/mcp"
    transport: "http"
    auth_type: "bearer_token"
    auth_value: os.environ/ARGOCD_MCP_INBOUND_TOKEN
    allow_all_keys: true
  openrouter_mcp:
    url: "https://mcp.openrouter.ai/mcp"
    transport: "http"
    auth_type: "bearer_token"
    auth_value: os.environ/OPENROUTER_API_KEY
    allow_all_keys: true
  tailscale_mcp:
    url: "http://tailscale-mcp:3001/mcp"
    transport: "http"
    auth_type: "bearer_token"
    auth_value: os.environ/TAILSCALE_MCP_BEARER_TOKEN
    allow_all_keys: true
    # HexSleeves MCP SDK rejects non-localhost Host headers (403 Invalid Host);
    # its own MCP_ALLOWED_HOSTS check runs after this SDK layer.
    static_headers:
      Host: "localhost"
    allowed_tools:
      - list_devices
      - device_action
```

## Consequences

- **Sensitive data exposure.** With one shared group (D6), Gemini free (outside
  EEA) and some OpenRouter providers (NVIDIA, Liquid, Stealth) may train on
  prompts, and Z.ai (D12) is a China-based provider whose data retention /
  training terms are **unverified**. Clients that handle sensitive data
  should use a paid model directly rather than routing through the free chain.
- **MCP upstreams hold real credentials (D13).** Agents authenticate only to
  LiteLLM; upstream tokens (ArgoCD `cursor-mcp` read-only token, OpenRouter key,
  Tailscale API key) live in LiteLLM's env from the ADR-052 Secret. `allowed_tools` is a
  LiteLLM-side tool filter, not an authorization boundary — the upstream
  credential itself must be scoped: ArgoCD uses the read-only `cursor-mcp`
  account, while the Tailscale key is admin-scoped
  (`TAILSCALE_ALLOWED_TOOL_RISK=admin`, owner decision 2026-12-16) and the
  LiteLLM config filters it to `list_devices` + `device_action`. OpenRouter MCP
  reuses the OpenRouter API key. MCP endpoints are never exposed beyond the
  tailnet.
- **Admin UI SSO is capped at 5 users without a licence (D15).** A sixth UI
  user needs a LiteLLM Enterprise licence or a non-SSO login. API clients
  (agents) use virtual keys, not SSO, so the cap does not apply to them.
  Pocket ID group membership, not the LiteLLM client, decides who can sign
  in: only members of `litellm-admins` pass the client's
  `allowed_user_groups`, non-members are refused. Admin role mapping is
  `PROXY_ADMIN_ID` set to the owner's Pocket ID `sub` (owner, 2026-12-16;
  [SSO permissions](https://docs.litellm.ai/docs/proxy/access_management/sso_permissions));
  other group members are not admins unless added there or promoted. Group
  membership is managed in Pocket ID (UI or API), not Terraform.
- **OpenRouter RPD is account-wide.** The LiteLLM `rpd` setting is per-deployment;
  the real OpenRouter limit counts across all `:free` variants and all deployments
  using the same key. The `rpd: 1000` in config is a soft ceiling — the actual
  limit is enforced by OpenRouter.
- **Groq per-account limits.** Groq and OpenRouter quotas are **per
  account/project**, while LiteLLM `rpd`/`rpm` counters are **per deployment**.
  Deployments sharing one key have separate LiteLLM counters but a shared
  real-world limit — Groq values should be halved or only one deployment per
  model should be used.
- **No Redis at start.** Rate-limit counters and cooldown state are per-pod.
  Restarting the pod resets counters. Acceptable for a single replica; Redis
  is needed before scaling.
- **Free model volatility.** The free provider landscape changes frequently:
  GitHub Models was retired (2026-07-30); Mistral Free has no API; Hugging Face
  gave $0 credits to free users from 2026-10; OpenRouter `:free` models have
  expiration dates. The chain is configuration, not architecture — it requires
  periodic review.
- **OpenRouter streaming errors.** A stream may abort mid-response with
  `finish_reason: "error"` (HTTP 200 already sent). LiteLLM only falls back if
  the stream fails before the first chunk, so partial responses may reach the
  client.
- **ToS grey zones.** Gemini free ToS states "professional or business purposes,
  not consumer use" and EEA users get "Paid Services" terms only when making API
  Clients available to users — personal gateway applicability is **unverified**.
  Groq's ToS says "not for consumer use" and prohibits resale; personal gateway
  is likely ok but distributing access to third parties is not confirmed.
- **Quota monitoring deferred.** Tracked as a follow-up issue in this repository: Prometheus/Grafana metrics
  + quarterly free-list review. Until then, rely on `x-litellm-*` response
  headers and OpenRouter's `/key` endpoint for remaining quota. (Spend logs and
  per-model usage are available meanwhile in the Admin UI and in OpenRouter's
  own dashboard — D11.)
- **Exhausted free quotas fall through to paid Entrim (D7), capped at $10
  per 30 days.** The cap is a proxy-wide `max_budget`; once it is reached,
  requests fail until the period resets. The cap counts only if the paid
  deployment carries `input_cost_per_token`/`output_cost_per_token`, so
  update them when Entrim's prices change. Entrim's rate limits are
  unpublished. Entrim already works through LiteLLM's `openai/` provider
  with `api_base` in the local POC (owner, 2026-12-10). While the trial
  credit lasts, the POC puts Entrim **first** in `free` to spend the credit
  before it expires; once the credit is gone, Entrim returns 402 and the chain
  falls through to the free providers. That ordering is POC-only. In the
  cluster, Entrim stays the `paid` tail (D7). The current credit expires about
  2026-12-24; the owner tops up if testing is not finished before then
  (amendment, owner, 2026-12-16).

## Test plan

Proved on the k3d sandbox per the
[`testing-app-changes`](../../.agents/skills/testing-app-changes/SKILL.md)
skill; the evidence goes in the implementation PR.

1. Argo CD Application `Synced`/`Healthy`; LiteLLM pod `Ready`;
   `GET /health/readiness` returns 200 with the database connected.
2. `GET /v1/models` with the master key lists `free`; one chat completion
   through `model: free` returns 200 and appears in the spend log.
3. **Fallback:** set an invalid key on the `order: 1` deployment; the same
   request still returns 200 and the spend log shows the next provider
   (proves `num_retries` covers the chain).
4. **Paid tail:** with every `free` deployment failing (invalid keys), the
   request is answered by `paid` (Entrim). The spend log shows a **non-zero**
   cost for that request, which proves `max_budget` sees it.
5. **Reloader:** change a value in the LiteLLM Secret (encrypted source file,
   then ESO refresh); the Deployment rolls out a new pod without a manual
   restart (ADR-015).
6. Admin UI `/ui` signs in through Pocket ID (D15) over the sandbox Tailscale
   Ingress for a `litellm-admins` member and refuses a non-member;
   `GET /mcp-rest/tools/list` shows all three D13 upstreams (Tailscale, ArgoCD,
   OpenRouter) as `ok`, with Tailscale exposing only `list_devices` and
   `device_action`.

## Links

- [Local POC files](#local-poc-files) — sanitized local POC (`docker-compose.yml`, `litellm_config.yaml`)
- [LiteLLM docs](https://docs.litellm.ai/docs/)
- [Tailscale certificates on k3d](../agents/tailscale-certificates.md)
- [ADR-052](ADR-052-eso-sops-provider.md) — current app Secret delivery path
