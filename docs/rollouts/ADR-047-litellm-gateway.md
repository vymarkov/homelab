# ADR-047 rollout — LiteLLM gateway

- ADR: [ADR-047](../decisions/ADR-047-litellm-gateway.md) — LiteLLM as the LLM
  gateway with free-tier routing.
- Implementation PR: [#28 (GitHub — CI and canonical
  review)](https://github.com/vymarkov/homelab/pull/28) ·
  [mirror PR #5 (Forgejo)](https://forgejo.tailc64409.ts.net/vymarkov/homelab/pulls/5).
- Implementation branch: `feat/adr-047-litellm-gateway`.
- Target release: **pending** — no tag is assigned yet; this plan attaches to
  the release that publishes the merged PR.
- Sandbox evidence: the two evidence comments on the implementation PR
  (ADR test plan 1–6, k3d `homelab-sandbox-102`).

## Scope

New, optional component. `litellm_enabled` defaults to `false`; the `k3d`
overlay enables it for the sandbox, the prod overlay stays off, and a consumer
opts in explicitly. Affected components:

- Terraform: `terraform/litellm.tf` (ConfigMap `litellm-public`,
  Tailscale Ingress), `terraform/network-policies.tf`
  (`litellm_allow_ingress`), `terraform/pocketid-oidc.tf` (group
  `litellm-admins`, client `litellm`, seeded Secret `litellm-oidc`), the
  Homepage tile via `locals`, and the `litellm_enabled` variable.
- Argo rows in `argocd/config/features.yaml` (+ the `k3d` overlay):
  `app-litellm-database` (directory `argocd/litellm`, ESO variant
  `argocd/litellm/eso`, namespace `postgresql`, wave 5) and `app-litellm`
  (official chart `ghcr.io/berriai/litellm-helm` `1.110.4`, values
  `argocd/apps/litellm`, namespace `platform-apps`, wave 10).
- Shared CNPG values: the `litellm` managed role in
  `argocd/platform/cnpg-cluster/values.yaml` (ungated — see Recovery).
- Guard script `scripts/check-litellm.sh` (not yet wired into CI).

Breaking changes: none. Downtime: none (additive). Consumers are root modules
in the private deployment repo consuming this repository's `terraform/`
module. **No manual data migration** — LiteLLM applies its own schema on
first start (single replica; the chart's migration Job is off by design), so
this plan still includes the normal upgrade and verification steps.

Supported starting versions: any deployment on the ESO secrets path
([ADR-052](../decisions/ADR-052-eso-sops-provider.md)) with Pocket ID healthy
([ADR-006](../decisions/ADR-006-pocket-id-oidc-deploy-order.md)), **on the
latest published release tag before this one**. A consumer pinned lower first
takes the catch-up hop in Upgrade step 1, as its own apply: this release adds
only LiteLLM files on top of that tag, so mixing the two hides unrelated
changes in the plan.

## Prerequisites

- Pocket ID deployed and Healthy; `pocketid_oidc_enabled = true` (the app
  sits at sync wave 10, after Pocket ID).
- The CNPG cluster `postgresql` in namespace `postgresql` (the shared values
  already declare the `litellm` role; its password Secret is rendered by ESO).
- The ADR-052 secrets path active: ESO + `eso-sops-provider`, the SOPS age key
  for the consumer's secrets repo, `secrets_repo_branch` pointing at the
  branch that carries the consumer's encrypted files.
- Consumer-supplied values (placeholders, **never secrets in Git**): provider
  API keys (`GROQ_API_KEY`, `CLOUDFLARE_API_KEY`, `CLOUDFLARE_ACCOUNT_ID`,
  `GEMINI_API_KEY`, `OPENROUTER_API_KEY`, `ZAI_API_KEY`, `ENTRIM_API_KEY`
  only if the paid tail is wanted), `LITELLM_MASTER_KEY`, `UI_PASSWORD`,
  `TAILSCALE_API_KEY`, `TAILSCALE_MCP_BEARER_TOKEN`,
  `ARGOCD_MCP_INBOUND_TOKEN`, `ARGOCD_API_TOKEN` (a token of a read-only
  account on the consumer's own Argo CD, e.g. an `apiKey` account bound to
  `role:readonly`, created with `argocd account generate-token`), and
  `PROXY_ADMIN_ID` (the owner's Pocket ID user `sub`, read from the Pocket ID
  admin UI **before** the apply; it must be in the Secret when the pod
  starts). `DATABASE_URL` is **generated for the consumer's CNPG** — one full
  URI in one Secret key (ADR-005); never copy another environment's URI.
- The consumer's secrets repo is reachable by the ESO provider on the branch
  named by `secrets_repo_branch`; the two files from the templates below
  must be committed there **before** the apply (ESO key paths
  `platform-apps/litellm` and `postgresql/postgresql-litellm-role`).
- Templates: `examples/complete/secrets/sopssecret-litellm.yaml.example` and
  `sopssecret-postgresql-litellm-role.yaml.example` list every key.
- Tailscale operator on the tailnet; the Ingress creates the device
  `litellm-<env>` with automatic TLS.

## Upgrade

Run Terraform from the consumer's root module — never from this repository's
reusable `terraform/`.

1. **Catch-up (only if the consumer is not on the latest published tag
   before this release).** Bump `release_version` to that tag in its own
   plan/apply, without LiteLLM. Expect only that tag's changes (for example
   v0.3.0 → v0.5.1 touches 26 files: ExternalSecret and ApplicationSet edits
   plus two Terraform files). Before going on, every Argo Application is
   `Synced`/`Healthy` and every ExternalSecret is `SecretSynced`.
2. Create the two encrypted SopsSecret files from the templates with the
   consumer's values and their age key (`sops`), including `PROXY_ADMIN_ID`
   read from Pocket ID, and commit them to the consumer's private secrets
   repo on `secrets_repo_branch`.
3. In the consumer's root module make **one change**: bump `release_version`
   to the release tag that publishes this PR (pending; the tag is set at
   publication), set `litellm_enabled = true`, and add
   `"app-litellm-database"` and `"app-litellm"` to
   `argocd_app_enable_overrides` (ADR-038). There is no features overlay file
   to edit: both rows stay `enabled: "false"` in `features.yaml` and this
   variable turns them on for this cluster only. Run `terraform plan`.
   Expect additions: ConfigMap `litellm-public`, Ingress `litellm`, Pocket ID
   group `litellm-admins` + client `litellm` + seeded Secret `litellm-oidc`,
   and the Homepage tile annotations (plus NetworkPolicy
   `litellm-allow-ingress` only when `network_policies_enabled = true`; the
   default is `false`, and a CNI without NetworkPolicy support such as
   flannel would not enforce it anyway). The sandbox plan was 5 add / 1 change
   / 0 destroy; the one change may only be the Argo code revision or
   override parameters. **Stop if the plan replaces or destroys anything, or
   changes anything else.**
4. `terraform apply`. Argo syncs the database CR and the role ExternalSecret
   first (wave 5), then the gateway (wave 10). CNPG CRs may stay OutOfSync
   until the operator CRDs are established — expected, not an error.
5. **CNPG role window.** The `litellm` role is in the shared cluster values,
   so it appears as soon as the new revision syncs, a moment before the
   ExternalSecret `postgresql-litellm-role` renders its Secret. The operator
   reports that one role under `status.managedRolesStatus.cannotReconcile`
   (its CRD documents this for an unfetchable password Secret); the other
   roles are unaffected. It must clear on its own. Check:
   `kubectl -n postgresql get cluster postgresql -o jsonpath='{.status.managedRolesStatus}'`
   → `litellm` under `reconciled`, `cannotReconcile` absent, every existing
   role still `reconciled`. If it persists, force-sync the ExternalSecret
   (`external-secrets.io/force-sync`).
6. **Pocket ID membership.** Terraform creates `litellm-admins` empty. Add the
   owner to it in the Pocket ID admin UI; until then SSO refuses everyone
   (the bootstrap `UI_USERNAME`/`UI_PASSWORD` login still works).
7. Wait until ESO renders Secret `litellm`, the pod is `3/3` (gateway + two
   MCP sidecars), and the Reloader annotation records the load.

Keep steps 3–4 in one apply: splitting it leaves the `litellm` role in the
cluster values without its Secret until the second apply. Existing consumers of another
LiteLLM (for example an agent whose `hermes_mcp_gateway_url` points at a
workstation) are not repointed by this rollout; change that separately.

## Verification

Plan review before apply (step 3 stop conditions). Then, in order:

- Both Argo Applications `Synced`/`Healthy`; pod `3/3`.
- `GET /health/liveliness` on the gateway → `200` with `db: connected`.
- Model group `free` returns `200` (sandbox evidence: served by
  `groq/openai/gpt-oss-120b`); invalid-key failover still returns `200`;
  the paid tail reaches Entrim (`api.entrim.ai`) with the spend cap in place.
- SSO: a `litellm-admins` member signs in through Pocket ID as `proxy_admin`;
  a non-member account is refused. Until SSO is confirmed, the bootstrap
  `UI_USERNAME`/`UI_PASSWORD` login still works.
- MCP: `GET /mcp-rest/tools/list` with the master key → `tailscale_mcp` 2
  (`list_devices`, `device_action` only), `argocd_mcp` 11, `openrouter_mcp`
  33; a real `:free` OpenRouter completion returns `200`.

Verified on the k3d sandbox: all of the above (PR evidence comments).
Consumer-specific and therefore re-verified by the consumer with the same
commands: their provider keys, their tailnet name and MagicDNS host, their
Argo CD `cursor-mcp` token scope, and their Pocket ID group membership.

## Recovery

- Rollback is an opt-out, not a hand uninstall: set `litellm_enabled = false`
  (the next `terraform apply` removes the ConfigMap, Ingress, NetworkPolicy,
  Pocket ID group/client/Secret and Homepage tile annotations) and remove the
  two names from `argocd_app_enable_overrides` (Argo deletes both
  Applications and their namespaced resources, including the CNPG `Database`
  CR and the role ExternalSecret). Keep `release_version` on the new tag: the
  `litellm` role stays in the shared values, so see the role caveat below.
- **Role caveat (spec question Q4, open):** the `litellm` managed role is
  declared in the shared `cnpg-cluster` values and is *not* gated by
  `litellm_enabled`. Before removing the `app-litellm-database` row, either
  keep the role Secret (persist the rendered `postgresql-litellm-role` Secret
  in the consumer's secrets repo) or remove the role from the cluster values
  in the same change — otherwise the cluster references a Secret that no
  longer exists.
- **Data:** LiteLLM keeps only its own spend/log history in the `litellm`
  database. The Database CR sets no `reclaimPolicy`; the operator's default
  for the consumer's pinned version decides whether the physical database is
  dropped with the CR — verify against the CNPG docs for that version, and
  take a fresh CNPG backup first if the history matters. Re-enabling
  re-creates the database (empty) and the role from the SopsSecret values.
- No state or data migration exists, so there is nothing else to reverse;
  the encrypted secrets remain in the consumer's private repo.
- If the pod crash-loops after a value change, fix the value in the
  SopsSecret and force an ESO sync (`external-secrets.io/force-sync` on the
  ExternalSecret) — never hand-edit the rendered Secret.
