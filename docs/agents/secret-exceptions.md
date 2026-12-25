# Agent notes: Day-2 secret exceptions (ADR-005)

Moved verbatim from `AGENTS.md` (loaded lazily; `AGENTS.md` links here).

Exceptions (document clearly when they apply):

- **Age private key** for the operator itself = permanent TF / documented
  one-shot bootstrap (**never in Git**; bootstrap forever / DR re-seed).
- **Until the operator is Healthy** (ADR-005 Phase B/C), temporary TF secret
  seeding remains allowed for **migration only**.
- **Offline SOPS + age** encrypted tfvars live in the private `homelab-infra`
  deployment repo (not an in-cluster path).
- **Backstage GitHub token**: TF `Secret/backstage-github` (`platform-apps`,
  key `GITHUB_TOKEN`) reuses `argocd_github_token` (read-only repo token),
  same kind as `coder-github-external-auth`; no `GITHUB_TOKEN` in the
  Backstage SopsSecret ([ADR-018](../decisions/ADR-018-backstage.md) §5/§6).
- **Verdaccio S3 + htpasswd** (ADR-026): TF `Secret/verdaccio-s3` and
  `Secret/verdaccio-htpasswd` in `platform-apps`. Garage or external-S3 values
  are per-cluster so they cannot live in one git SopsSecret. Shared Garage
  bootstrap key in v1; no rotation. `verdaccio_htpasswd` is pre-built bcrypt
  (Terraform does not hash).
- **Vaultwarden backup S3** (ADR-041, spec OQ3): TF `Secret/vaultwarden-backup-s3`
  in `vaultwarden` for the nightly `/data` archive CronJob. Same reason and
  shared Garage key as Verdaccio; only created when Garage is on. Without
  Garage the owner creates this Secret (keys `AWS_ENDPOINT_URL`,
  `AWS_DEFAULT_REGION`, `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `BUCKET`).
- **T3 relay mint key** (ADR-038 on k3d, ADR-039 in the module and prod; owner
  decisions, 2026-11-30): TF `Secret/t3-relay-mint` in `t3-relay` from
  `tls_private_key` in `terraform/t3-relay.tf` (flag `t3_relay_enabled`); the
  key lives in the Terraform state of the consumer's backend. A new key means
  machines probably have to re-link.
- **GitHub Actions runner PAT** (ADR-027): TF `Secret/gha-runner-github` in
  `arc-runners` (key `github_token`) from `gha_runner_github_token`. k3d:
  YAML `gha_runners.github_token` in the **committed** SOPS file
  `examples/complete/secrets.enc.yaml` (`examples/complete/main.tf` maps it).
  Prod: `gha_runner_github_token` in that cluster’s tfvars (private repo).
  Fixed scale-set name `gha-runners` in Git values. `examples/complete`
  defaults the TF flag **false** and `features.k3d.yaml` omits ARC apps
  (shared name; opt-in). Enable on **one** cluster with
  `TF_VAR_github_actions_runners_enabled=true` plus both ARC entries in
  that profile overlay. Never Helm values.
- **Cloudflare API token** (ADR-036): TF `Secret/cloudflare-secrets` in
  `cloudflare-operator-system` (key `CLOUDFLARE_API_TOKEN`) from
  `cloudflare_api_token`, only when that var is set. Terraform also uses it
  (zone lookup, Atuin WAF rule), so it cannot be a SopsSecret. Unset in
  `examples/*`. Never Helm values.
- **Cursor self-hosted agent `extra_env`** (ADR-046 / atlas Phase 1): module
  input `cursor_extra_env_secret` (`map(string)`, sensitive) is merged with the
  non-secret `config.extra_env` inside
  `terraform/modules/cursor-self-hosted-agents` into TF
  `Secret/cursor-extra-env` (`platform-apps`). k3d: YAML `cursor.extra_env` in
  committed `examples/complete/secrets.enc.yaml`. Prod: same key in that
  cluster's encrypted tfvars. Never Helm values or `main.tf.json`.
- **Hermes Agent keys** (ADR-029): TF `Secret/hermes-leader` in
  `platform-apps` (`OPENROUTER_API_KEY`, `TELEGRAM_BOT_TOKEN`,
  `API_SERVER_KEY`, `MCP_GATEWAY_KEY`) from `hermes_openrouter_api_key` /
  `hermes_telegram_bot_token` / `hermes_api_server_key` /
  `hermes_mcp_gateway_key`. k3d: YAML `hermes.*` in the local (gitignored)
  `examples/complete/secrets.enc.yaml`. Prod: those vars in that cluster’s
  tfvars (private repo). Workload is Argo `hermes-roster`; never Helm values.
  The `config.yaml` `mcp_servers.litellm` header is `${MCP_GATEWAY_KEY}`:
  Hermes interpolates it only from the runtime `HERMES_HOME/.env` on the PVC
  (600, per-profile scope), not from container env — after a PVC or cluster
  rebuild, re-add `MCP_GATEWAY_KEY=<value>` there from the Secret.
- **Forgejo S3 keys and backup keys** (ADR-043): TF `Secret/forgejo-s3`
  (`MINIO_*` for app.ini `[storage]`) and `Secret/forgejo-backup-s3` (`AWS_*`,
  `BUCKET`), all in `platform-apps`. Garage keys are per cluster, so they cannot
  live in one git SopsSecret (Verdaccio / Vaultwarden pattern). The S3 values come from
  Garage, or on a cluster without Garage from the `forgejo_s3_*` variables (prod: R2 keys
  in that cluster's encrypted tfvars). `forgejo-backup-s3` is gated
  on `forgejo_backup_enabled`. The workload reads them by
  `secretKeyRef` / `envFrom`; never Helm values. Database URI, admin password and
  role password stay SopsSecrets.
- **OIDC client Secrets come from pocket-id-operator** (ADR-037, replaces the
  Terraform-seeded `coder-oidc`, `homepage-oidc`, `backstage-oidc`,
  `onetimesecret-oidc`, `vaultwarden-oidc`, `forgejo-oidc` and `litellm-oidc`,
  and the `oidc.pocketid.clientSecret` Helm value of Argo CD). The operator
  (Argo row `platform-pocket-id-operator`, namespace `pocket-id-operator-system`)
  writes one Secret per confidential client in the client's own namespace
  (`coder`, `homepage`, `vaultwarden`, `jellyfin`, `platform-apps`, and `argocd-oidc` in
  `argocd`); Hermes and T3 Code are public clients with none. It is an operator
  with cluster-wide Secret access (its ClusterRole can get, list, watch and
  delete every Secret, and it has no narrower mode), like ESO in ADR-052. The
  values never reach Git, Helm values or Terraform state. Anything that can
  mount Secrets in `platform-apps` can read the four there (`backstage-oidc`,
  `onetimesecret-oidc`, `forgejo-oidc`, `litellm-oidc`; ADR-019 review stays the
  wall). `STATIC_API_KEY` stays the TF `Secret/pocket-id-static-api` the operator
  authenticates with (it has every admin scope; `clientCredentials` with
  narrower scopes is a later hardening step). The OneTimeSecret oauth2-proxy
  cookie secret is not one of these: it is Secret `onetimesecret-cookie`
  (SopsSecret or ExternalSecret, ADR-052).
- **Jellyfin SSO plugin config** (ADR-056 decision 7): the plugin reads its
  client secret only from `/config/plugins/configurations/SSO-Auth.xml`. The init
  container `sso-config` copies `client_id`, `client_secret` and `issuer_url`
  from the operator-made Secret `jellyfin-oidc` into that file on the config PVC
  (mode 0600) at every start. The secret is therefore in plain text on the PVC
  and in every copy of it. The Secret always wins; a rotation rewrites the file
  after the Reloader restart. Never Helm values.
