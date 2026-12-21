# ADR-047 implementation — design

Date: 2026-12-21. Status: **standing go to implement (owner's scheduled
automation prompt); ADR-047 is Accepted (owner, 2026-12-16)**. The go covers
one PR and a k3d sandbox proof only: no merge, no production change.
Implements [ADR-047](../../decisions/ADR-047-litellm-gateway.md) D1–D16 and
its Test plan.
Plan: [2026-12-21-adr-047-litellm-gateway.md](../plans/2026-12-21-adr-047-litellm-gateway.md).
Branch: `feat/adr-047-litellm-gateway`.

## Intent

Run LiteLLM in Kubernetes as the tailnet-only LLM and MCP gateway (D1).
`examples/complete` and the k3d overlay turn it on; the prod overlay keeps it
off. It routes the shared `free` model group through five free providers,
falls back to the paid Entrim tail under a $10 / 30 d cap, aggregates three
MCP upstreams behind `/mcp`, and serves the Admin UI with Pocket ID SSO.

## Goals

- Argo rows `app-litellm-database` (CNPG Database + role) and `app-litellm`
  (official LiteLLM Helm chart) in `platform-apps`, chart and image pinned.
- `config.yaml` from the ADR cluster example (not the POC ordering).
- Three MCP upstreams (Tailscale, ArgoCD, OpenRouter) reachable only by LiteLLM.
- Pocket ID group `litellm-admins`, client `litellm`, TF-seeded Secret
  `litellm-oidc`, all gated per issue #109.
- Terraform Tailscale Ingress `litellm${ts_suffix}` with the Homepage tile.
- App Secrets through ESO + eso-sops-provider (ADR-052), with complete
  Reloader annotations (ADR-015).
- Sandbox proof of every ADR Test plan item.

## Non-goals

- Enabling LiteLLM in prod (`features.prod.yaml`, prod tfvars). Off.
- Valkey / more than one replica (D8 follow-up).
- Pointing Hermes at the cluster gateway. Hermes keeps
  `hermes_mcp_gateway_url` on the workstation gateway until a follow-up.
- Quota monitoring (D10 follow-up issue).
- Setting `disable_env_credential_login: true`. Planned as a documented
  follow-up in `TODO.md` after SSO works (D11, D15).
- Changing ADR-047 text or status.

## Facts checked 2026-12-21 that change how

| # | ADR text | Found | Resolution |
| --- | --- | --- | --- |
| R1 | D14: chart `oci://ghcr.io/berriai/litellm/chart` (`litellm`) | That ref answers 404 (`name unknown`). The official chart is `oci://ghcr.io/berriai/litellm-helm` (chart `litellm-helm`, same publisher, the Helm deploy docs' chart). Latest non-rc version `1.110.4` (appVersion `1.110.4`). | Row `chartRepo: ghcr.io/berriai` (no `oci://` prefix: Argo OCI probe, like the ARC rows), `chart: litellm-helm`, `chartVersion: "1.110.4"`. Same chart D14 means; only the address differs. |
| R2 | D14: image tag pinned, never `main-stable`; POC ran 1.113.0 | Image tags are `vX.Y.Z`. `v1.113.0` exists, index digest `sha256:fa0193a7d76e0c23df25d7dc1012724a18e833267242572001a7b470f4e1c982`. Newest stable is `v1.114.2`. | `image.tag: v1.113.0@sha256:fa0193a7…c982` (the POC-proven version), `pullPolicy: IfNotPresent`. The chart lags the image; chart 1.110.4 renders no 1.113-specific settings. |
| R3 | D15: `litellm-<env>` host from `global.tsSuffix`; Homepage tile in chart values (adding-an-app) | Only `chart: app-template` gets `valuesObject.global` (applicationset.yaml). The LiteLLM chart's Ingress does not `tpl()` hosts. | Forgejo pattern (ADR-043): chart `ingress.enabled: false`; `terraform/litellm.tf` owns the Tailscale Ingress (`litellm${local.ts_suffix}`) and ConfigMap `litellm-public` (per-cluster URLs). Tile from `local.homepage_annotations["litellm"]`, asserted in `scripts/check-homepage-tf.sh` (not `check-homepage-appset.sh`, which covers chart-values tiles). |
| R4 | D11: one URI in one Secret key | Chart `db.useExisting` emits `DATABASE_HOST` / `_USERNAME` / `_PASSWORD` / `_NAME` and builds the URL from them; `db.deployStandalone` runs a Bitnami Postgres. | `db.useExisting: false`, `db.deployStandalone: false` (chart emits no DB env). `DATABASE_URL` comes from Secret `litellm` by `secretKeyRef`. |
| R5 | — | Chart `migrationJob` is an Argo `PreSync` hook. It would run before ESO creates Secret `litellm` in the same sync, sit in `CreateContainerConfigError` and block the first sync. | `migrationJob.enabled: false`. The proxy runs its own startup schema update (the chart sets `DISABLE_SCHEMA_UPDATE` only when the Job is on). Safe with one replica (D8); revisit with Valkey. |
| R6 | D13 config: `http://tailscale-mcp:3001/mcp`, `http://argocd-mcp:3000/mcp` (compose service names) | Chart has `extraContainers` (rendered with `tpl`), `volumes`, `extraEnvVars`. It cannot host separate Deployments except through untemplated `extraResources`. | Both npm upstreams run as **sidecars in the LiteLLM pod**, bound to `127.0.0.1`. URLs become `http://localhost:3001/mcp` and `http://localhost:3000/mcp`. Package pins, risk level, `allowed_tools`, bearer tokens and `static_headers` stay as D13. |
| R7 | — | Without `masterkeySecretName` the chart creates `<fullname>-masterkey` with a random key (a second, unmanaged secret). | `masterkeySecretName: litellm`, `masterkeySecretKey: LITELLM_MASTER_KEY`. |
| R8 | ADR-052: encrypted source under `examples/complete/secrets/` | `just dummy-secrets-init` refuses to add files beside an existing set. | The two new `*.enc.yaml` are rendered with gomplate + the shared lib and encrypted with `sops --config examples/complete/secrets/.sops.yaml --filename-override …` (plan Task 3). |
| R9 | ESO provider reads branch `master` in `examples/complete` | `secrets_repo_branch = "master"` is a literal in `examples/complete/main.tf`. | Sandbox test overrides it to the branch in the state checkout's gitignored `*_override.tf`, and resets it to `master` after merge (plan Task 9, Task 11). |
| R10 | `node:22-alpine` for both npm upstreams | Tag floats. Index digest `sha256:83d923b3c7447fd998cbada9d918d67f64efc7375a104f4ce681f0e8cd496400` (2026-12-21). npm latest is still `argocd-mcp@0.9.0` and `@hexsleeves/tailscale-mcp-server@1.3.4`. | `node:22-alpine@sha256:83d923b3…6400`. |

## Architecture

```text
tailnet client ──HTTPS──► Tailscale Ingress litellm${ts_suffix} (Terraform, platform-apps)
                              │
                              ▼
            Service litellm:4000 ─► Pod (Deployment litellm, 1 replica, chart litellm-helm 1.110.4)
               ├─ container litellm      :4000  /v1/*, /mcp, /ui, /sso/callback
               │     config.yaml  ◄── ConfigMap litellm-config (chart proxy_config)
               │     env          ◄── Secret litellm (ESO), Secret litellm-oidc (TF),
               │                      ConfigMap litellm-public (TF), literal values
               ├─ container tailscale-mcp 127.0.0.1:3001 (npx @hexsleeves/tailscale-mcp-server@1.3.4)
               └─ container argocd-mcp    127.0.0.1:3000 (npx argocd-mcp@0.9.0 http --stateless)
                                  │ read-only cursor-mcp token
                                  ▼
                     http://argocd-server.argocd.svc.cluster.local (sandbox Argo CD)
litellm ──HTTPS──► providers (Groq, Cloudflare, Gemini, Z.ai, OpenRouter, Entrim)
litellm ──HTTPS──► https://mcp.openrouter.ai/mcp (Bearer OPENROUTER_API_KEY)
litellm ──TCP──► postgresql-rw.postgresql.svc:5432/litellm (CNPG, DATABASE_URL)
Pocket ID ◄── OIDC (client litellm, group litellm-admins) ── /sso/callback
```

Sidecar placement (R6) is the design choice: loopback binding means no
Service, no NetworkPolicy and no other pod in `platform-apps` can reach the
MCP upstreams. One Deployment means one Reloader annotation. Cost: each
sidecar runs `npx -y` at container start and needs egress to
`registry.npmjs.org` (same as the POC). Rejected: separate Deployments via
`extraResources` (untemplated, needs Services, reachable from the whole
shared namespace) and a second app-template row (two Applications for one
gateway).

## Objects and names

Release name = Argo app name `app-litellm`; `fullnameOverride: litellm`
gives every chart object the `litellm` / `litellm-*` name the
shared-namespace checklist requires.

| Object | Name | Owner |
| --- | --- | --- |
| Argo rows | `app-litellm-database` (directory, `postgresql`, wave 5), `app-litellm` (helm, `platform-apps`, wave 10) | `argocd/config/features.yaml` (off), `features.k3d.yaml` (on) |
| Deployment / Service | `litellm` / `litellm:4000` | chart |
| ServiceAccount | `litellm` (`create: true`, `automount: false`) | chart |
| ConfigMap `config.yaml` | `litellm-config` | chart (`proxy_config`) |
| ConfigMap per-cluster URLs | `litellm-public` | `terraform/litellm.tf` |
| Ingress | `litellm`, class `tailscale`, host `litellm${local.ts_suffix}` | `terraform/litellm.tf` |
| NetworkPolicy | `litellm-allow-ingress` (from `tailscale-system`, TCP 4000) | `terraform/network-policies.tf` |
| App Secret | `litellm` (ExternalSecret → `platform-apps/litellm`) | `argocd/apps/litellm/externalsecrets/` |
| OIDC Secret | `litellm-oidc` keys `client_id`, `client_secret` | `terraform/pocketid-oidc.tf` (ADR-005 exception, as `forgejo-oidc`) |
| Pocket ID | group `litellm-admins`, client `litellm` (confidential) | `terraform/pocketid-oidc.tf` |
| CNPG | Database `litellm` (owner `litellm`), role `litellm`, Secret `postgresql-litellm-role` | `argocd/litellm/`, `argocd/platform/cnpg-cluster/values.yaml` |

## `config.yaml` (chart `proxy_config`)

Copy the ADR `config.yaml` example verbatim for `model_list`,
`litellm_settings` and `router_settings`:

- `free`: Groq `groq/openai/gpt-oss-120b` (rpm 30, tpm 8000, rpd 1000,
  tpd 200000, order 1); Cloudflare `cloudflare/@cf/meta/llama-3.3-70b-instruct-fp8-fast`
  (rpm 300, order 2); Gemini `gemini/gemini-3.8-flash` (rpd 20 only, D16,
  order 3); Z.ai `zai/glm-4.7-flash` (no limits, order 4); OpenRouter
  `openrouter/openrouter/free` (rpm 20, rpd 1000, order 5).
- `paid`: `openai/deepseek-ai/DeepSeek-V4.1-Flash-1017`,
  `api_base: https://api.entrim.ai/v1`, `input_cost_per_token: 0.0000002`,
  `output_cost_per_token: 0.0000006`.
- `litellm_settings`: `num_retries: 5`, `request_timeout: 60`,
  `fallbacks: [{free: [paid]}]`, `max_budget: 10`, `budget_duration: 30d`.
- `router_settings`: `simple-shuffle`, `enable_pre_call_checks: true`,
  `optional_pre_call_checks: [enforce_model_rate_limits]`, `allowed_fails: 3`,
  `cooldown_time: 60`. Redis keys stay commented out (D8).
- `general_settings`: `master_key: os.environ/LITELLM_MASTER_KEY`,
  `database_url: os.environ/DATABASE_URL`, `ui_access_mode: admin_only`.
  `disable_env_credential_login` is **not** set in this PR.
- `mcp_servers`: as the ADR, with R6 URLs:
  `tailscale_mcp` → `http://localhost:3001/mcp`, `auth_value:
  os.environ/TAILSCALE_MCP_BEARER_TOKEN`, `static_headers: {Host: localhost}`,
  `allowed_tools: [list_devices, device_action]`; `argocd_mcp` →
  `http://localhost:3000/mcp`, `auth_value: os.environ/ARGOCD_MCP_INBOUND_TOKEN`;
  `openrouter_mcp` → `https://mcp.openrouter.ai/mcp`, `auth_value:
  os.environ/OPENROUTER_API_KEY`. All `transport: http`,
  `auth_type: bearer_token`, `allow_all_keys: true`.

Only `os.environ/…` references; no value in the ConfigMap is a secret.

## Environment inventory

Class: **S** = secret (Secret only), **C** = config (values, chart
ConfigMap or Terraform ConfigMap; never a Secret), **C\*** = see Q2.

### `litellm` container

| Env var | Class | Source |
| --- | --- | --- |
| `LITELLM_MASTER_KEY` (also chart's `PROXY_MASTER_KEY`) | S | Secret `litellm` |
| `DATABASE_URL` | S | Secret `litellm` (one full URI) |
| `UI_PASSWORD` | S | Secret `litellm` |
| `GROQ_API_KEY`, `CLOUDFLARE_API_KEY`, `GEMINI_API_KEY`, `OPENROUTER_API_KEY`, `ZAI_API_KEY`, `ENTRIM_API_KEY` | S | Secret `litellm` |
| `TAILSCALE_MCP_BEARER_TOKEN`, `ARGOCD_MCP_INBOUND_TOKEN` | S | Secret `litellm` (LiteLLM sends them outbound) |
| `CLOUDFLARE_ACCOUNT_ID`, `PROXY_ADMIN_ID` | C\* | Secret `litellm` (Q2) |
| `GENERIC_CLIENT_ID`, `GENERIC_CLIENT_SECRET` | S | Secret `litellm-oidc` keys `client_id`, `client_secret` (TF-seeded, never hand-generated) |
| `PROXY_BASE_URL`, `GENERIC_AUTHORIZATION_ENDPOINT`, `GENERIC_TOKEN_ENDPOINT`, `GENERIC_USERINFO_ENDPOINT` | C | ConfigMap `litellm-public` (Terraform; per cluster) |
| `UI_USERNAME=admin`, `GENERIC_SCOPE="openid profile email"`, `GENERIC_USER_ID_ATTRIBUTE=sub` | C | `envVars` in `values.yaml` |

`PROXY_BASE_URL = https://litellm${ts_suffix}.${base_domain}`; the Pocket ID
callback is that URL + `/sso/callback`, byte for byte. Endpoints derive from
`local.pocket_id_app_url`: `/authorize`, `/api/oidc/token`,
`/api/oidc/userinfo` (verify against the live discovery document, plan Task 9).

The LiteLLM container gets each key by `secretKeyRef` (`extraEnvVars`), not
`envFrom`, so it never holds `TAILSCALE_API_KEY` or `ARGOCD_API_TOKEN`.

### `tailscale-mcp` sidecar

| Env var | Class | Source |
| --- | --- | --- |
| `TAILSCALE_API_KEY` | S | Secret `litellm` |
| `MCP_HTTP_BEARER_TOKEN` | S | Secret `litellm` key `TAILSCALE_MCP_BEARER_TOKEN` |
| `TAILSCALE_TAILNET="-"`, `TAILSCALE_ALLOWED_TOOL_RISK=admin`, `MCP_TRANSPORT=http`, `MCP_HTTP_BIND_HOST=127.0.0.1`, `MCP_HTTP_PORT="3001"`, `MCP_ALLOWED_HOSTS="localhost,127.0.0.1"` | C | literal |

Command: `npx -y @hexsleeves/tailscale-mcp-server@1.3.4 --http --host 127.0.0.1 --port 3001`.

### `argocd-mcp` sidecar

| Env var | Class | Source |
| --- | --- | --- |
| `ARGOCD_API_TOKEN` | S | Secret `litellm` (sandbox `cursor-mcp`, `role:readonly`; never a prod token) |
| `MCP_AUTH_TOKEN` | S | Secret `litellm` key `ARGOCD_MCP_INBOUND_TOKEN` |
| `ARGOCD_BASE_URL=http://argocd-server.argocd.svc.cluster.local`, `MCP_READ_ONLY="true"`, `MCP_BIND_ADDRESS=127.0.0.1` | C | literal (Argo CD server runs `--insecure`; the in-cluster URL is the cluster's own Argo CD) |

Command: `npx -y argocd-mcp@0.9.0 http --stateless --bind-address 127.0.0.1 --port 3000 --allowed-host-header localhost`.

### Secret `litellm` keys (template `sopssecret-litellm.yaml.example`)

Generated per render: `LITELLM_MASTER_KEY` (`sk-` + `hexsecret`),
`UI_PASSWORD` (`password`), `TAILSCALE_MCP_BEARER_TOKEN`,
`ARGOCD_MCP_INBOUND_TOKEN` (`hexsecret`), `DATABASE_URL`
(`getenv "LITELLM_DATABASE_URI"`, default
`postgresql://litellm:<password "litellm">@postgresql-rw.postgresql.svc:5432/litellm`).
Owner-supplied through the `user` helper (env at render time, else empty;
later `sops set`): `GROQ_API_KEY`, `CLOUDFLARE_API_KEY`,
`CLOUDFLARE_ACCOUNT_ID`, `GEMINI_API_KEY`, `OPENROUTER_API_KEY`,
`ZAI_API_KEY`, `ENTRIM_API_KEY`, `TAILSCALE_API_KEY`, `ARGOCD_API_TOKEN`,
`PROXY_ADMIN_ID`.

## Reloader (ADR-015)

Chart value `deploymentAnnotations` lands on the Deployment metadata:

```yaml
deploymentAnnotations:
  secret.reloader.stakater.com/reload: "litellm,litellm-oidc"
  configmap.reloader.stakater.com/reload: "litellm-config,litellm-public"
```

That is every Secret and ConfigMap the pod reads (enumerate from the render,
plan Task 4). The chart's `checksum/config` pod annotation also rolls on
`proxy_config` changes; the annotation is still required. `platform-apps` is
already on Reloader's list.

## Pocket ID (D15, issue #109, ADR-006)

In `terraform/pocketid-oidc.tf`, each `count` on
`var.pocketid_oidc_enabled && var.litellm_enabled` (the Secret also
`&& var.argocd_enabled`, like `forgejo_oidc`):

- `pocketid_group.litellm_admins` (`litellm-admins`, friendly
  "LiteLLM admins"), `depends_on = [pocketid_group.immich_users]`.
- `pocketid_client.litellm` (`client_id = "litellm"`, `is_public = false`,
  `pkce_enabled = false` unless LiteLLM's generic SSO is verified to send
  PKCE), `callback_urls = ["${local.litellm_url}/sso/callback"]`,
  `allowed_user_groups = [pocketid_group.litellm_admins[0].id]`.
- `kubernetes_secret_v1.litellm_oidc` (`litellm-oidc`, `client_id`,
  `client_secret`).

No outputs (Forgejo precedent). Group membership is managed in Pocket ID.
Bootstrap login `UI_USERNAME`/`UI_PASSWORD` stays until SSO is proven.

## Database (D11)

`argocd/litellm/postgresql-database.yaml` (Database `litellm`, owner
`litellm`, cluster `postgresql`, no extensions) with an identical copy in
`argocd/litellm/eso/` plus `externalsecret-postgresql-litellm-role.yaml`
(basic-auth, `cnpg.io/reload: "true"`) and the role template
`argocd/litellm/sopssecret-postgresql-litellm-role.yaml.example`. Role entry
`litellm` in `argocd/platform/cnpg-cluster/values.yaml` `cluster.roles`
(Q4).

## Secrets delivery (ADR-052)

- Templates (public, unencrypted): `argocd/apps/litellm/secrets/sopssecret-litellm.yaml.example`,
  `argocd/litellm/sopssecret-postgresql-litellm-role.yaml.example`.
- Encrypted sandbox sources (committed, sandbox age key):
  `examples/complete/secrets/sopssecret-litellm.enc.yaml`,
  `examples/complete/secrets/sopssecret-postgresql-litellm-role.enc.yaml`.
- ExternalSecrets: `argocd/apps/litellm/externalsecrets/externalsecret-litellm.yaml`
  (`eso-sops`, `dataFrom.extract.key: platform-apps/litellm`,
  `refreshInterval: 1h`, `Replace=true`) and the role one in
  `argocd/litellm/eso/` (`postgresql/postgresql-litellm-role`).

## Terraform

- `variables.tf`: `litellm_enabled` (bool, default `false`).
- `litellm.tf` (new): locals `litellm_ts_host`, `litellm_fqdn`,
  `litellm_url`, `litellm_service = "litellm"`, `litellm_port = 4000`;
  `kubernetes_config_map_v1.litellm_public` (`var.argocd_enabled &&
  var.litellm_enabled`); `kubernetes_ingress_v1.litellm_tailscale`
  (`&& var.tailscale_operator_enabled`, annotations
  `merge(local.tailscale_ingress_annotations, local.homepage_annotations["litellm"])`,
  `depends_on` the ConfigMap). Namespace via
  `kubernetes_namespace_v1.platform_apps.metadata[0].name`.
- `locals.tf`: `homepage_annotations.litellm` (name LiteLLM, group Tools,
  icon `mdi-robot-outline`, description "LLM + MCP gateway", href
  `https://litellm${local.ts_suffix}.${local.base_domain}`, pod-selector
  `app.kubernetes.io/instance=app-litellm`).
- `network-policies.tf`: `litellm_allow_ingress`
  (`var.network_policies_enabled && var.litellm_enabled`; labels
  `app.kubernetes.io/instance=app-litellm`, `app.kubernetes.io/name=litellm`).
- `examples/complete/main.tf`: literal `litellm_enabled = true`.

## Test plan mapping

Proved on the reused k3d sandbox (`homelab-sandbox`, env
`homelab-sandbox-105` today) per `testing-app-changes`; evidence in the PR.

| ADR test | How (plan Task 10) |
| --- | --- |
| 1 Synced/Healthy, Ready, `/health/readiness` 200 with DB | `kubectl` + port-forward; readiness JSON shows `db: connected` |
| 2 `/v1/models` lists `free`; one completion 200 in spend log | port-forward, master key from the Secret into a shell variable, never printed |
| 3 fallback on invalid `order: 1` key | `sops set` an invalid `GROQ_API_KEY` on the branch, force ESO refresh; spend log shows another provider |
| 4 paid tail with non-zero cost | all five free keys invalid; response from `paid`; spend log cost > 0. Entrim credit expires ~2026-12-24 (D7): run this first once keys exist |
| 5 Reloader | the test-3 Secret change rolls a new pod; `last-reloaded-from` names `litellm` |
| 6 SSO + MCP | `/ui` via the Tailscale Ingress: `litellm-admins` member signs in, non-member refused; `/mcp-rest/tools/list` lists three upstreams `ok`, Tailscale only `list_devices`, `device_action` |
| D15 certificate budget | before apply: plan adds exactly one Ingress and replaces none; host list diff = `+litellm-<env>` only |

## Open questions for the owner

The plan builds on each recommendation (coder.md step 4) and the PR lists them.

- **Q1. Real third-party keys in `examples/complete/secrets/`.** That
  directory is public ciphertext under the sandbox age key, documented as
  dummy (ADR-034 exception). Tests 2–4 and 6 need real provider, Tailscale
  and Argo keys.
  - A (recommended): commit `sopssecret-litellm.enc.yaml` there; the owner
    sets dedicated sandbox keys (separate provider keys, an expiring
    Tailscale key, the sandbox `cursor-mcp` token) with `sops set` from
    stdin. Same trust as the other files there; update the README sentence.
  - B: ship empty provider values; mark tests 2–4 and 6 "Not verified".
  - C: a second, private secrets source for the sandbox. Not supported by
    one `ClusterGitRepository` today.
- **Q2. `PROXY_ADMIN_ID` and `CLOUDFLARE_ACCOUNT_ID` are identifiers, not
  secrets, but per person / per account.**
  - A (recommended, no new examples variable): keys in Secret `litellm`,
    owner-supplied. Deviation from config-vs-secret, kept out of the public
    tree.
  - B: module variables → `litellm-public`, plus new `examples/complete`
    variables (AGENTS.md: ask before adding any).
  - C: literals in `values-k3d.yaml` (puts the owner's identity in the
    public repo).
- **Q3. Terraform ConfigMap `litellm-public`.** adding-an-app says ask
  before adding one. Reason: the chart gets no `global.*` (R3), same as
  `forgejo-public` (ADR-043). Recommended: add it.
- **Q4. CNPG role `litellm` in the shared `cnpg-cluster/values.yaml` while
  prod stays off.** Prod has no `postgresql-litellm-role`. Precedent:
  `forgejo`, `vaultwarden` roles ship the same way. Recommended: add it;
  the prod enable PR adds the prod role Secret.
