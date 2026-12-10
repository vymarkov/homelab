# ADR-050: Homepage MCP as an opt-in kustomize component, off in the base

- Status: Accepted (owner, 2026-12-10) — all k3d checks passed;
  implementation tracked separately
  ([PR #187](https://github.com/vymarkov/k8s-homelab/pull/187)), rollout plan
  in [docs/rollouts/ADR-050-homepage-mcp.md](../rollouts/ADR-050-homepage-mcp.md)
- Date: 2026-12-10
- Deciders: owner
- Related:
  - [ADR-013](ADR-013-homepage-dashboard.md) (Homepage as the lab dashboard)
  - [ADR-005](ADR-005-sops-in-cluster.md) (the MCP token is a `SopsSecret`)
  - [ADR-015](ADR-015-stakater-reloader.md) (Reloader annotations list every
    Secret and ConfigMap the Deployment reads; `homepage` is watched)
  - [ADR-034](ADR-034-public-homelab-repo.md) (public, consumer-neutral module;
    encrypted secrets live in the consumer repo)
  - [ADR-040](ADR-040-consumer-overlay-values.md) (consumer-held overrides
    instead of consumer values in this repo)
  - [ADR-033](ADR-033-prefer-git-over-runtime-scripts.md) (config is Git, not
    runtime writes)
  - ADR-047 LiteLLM gateway ([PR #169](https://github.com/vymarkov/k8s-homelab/pull/169),
    not merged): a possible MCP client of Homepage

## Context

gethomepage ships a built-in MCP server at `/api/mcp`. It lets an agent list,
read and validate the Homepage config files (and, if allowed, write them).
The owner wants it on the prod dashboard for agents. The prod deployment is
the private `homelab-infra` repo, a consumer of this module (ADR-034): its
`terraform-k8s/overlay/homepage/kustomization.yaml` pulls
`https://github.com/vymarkov/k8s-homelab//argocd/apps/homepage?ref=v0.15.0` as
a remote base, patches the `homepage` ConfigMap, and is wired to
`app-homepage` through `argocd_app_source_overrides` in its
`terraform-k8s/main.tf`. `argocd/apps/homepage/kustomization.yaml` exists for
exactly this use.

The question is where the switch lives: in the base, on for every consumer;
in the consumer overlay; or as an off-by-default piece of the base that a
consumer includes.

### Findings (checked 2026-12-10)

**Prod today.** Image `ghcr.io/gethomepage/homepage:v2.4.0`
(`argocd/apps/homepage/deployment.yaml`). `https://homepage.<tailnet>.ts.net/api/mcp`
returns 404, i.e. MCP is off. The pod has `HOMEPAGE_AUTH_ENABLED`,
`HOMEPAGE_AUTH_SECRET` and the OIDC variables, no `HOMEPAGE_MCP_*`.

**Version.** The MCP server arrived in **v2.0.0** ("Feature: homepage MCP
(#6771)", [release v2.0.0](https://github.com/gethomepage/homepage/releases/tag/v2.0.0)).
v2.4.0 has it and a fix to it ("Fix: prevent mcp operations losing var
placeholders (#7144)", [releases](https://github.com/gethomepage/homepage/releases)).
**No image bump is needed.** Latest upstream is v2.9.1 (2026-12-02); this ADR
does not change the pin. **Edition:** Homepage has a single open-source
edition (GPL-3.0, [repository](https://github.com/gethomepage/homepage)); MCP
is part of it, so there is no tier gate.

**Variables** ([docs: configs/mcp](https://gethomepage.dev/configs/mcp/),
confirmed in source at tag v2.4.0,
[`src/utils/mcp/homepage-mcp.js`](https://github.com/gethomepage/homepage/blob/v2.4.0/src/utils/mcp/homepage-mcp.js)):

| Variable | Behaviour at v2.4.0 |
|---|---|
| `HOMEPAGE_MCP_ENABLED` | Only the exact string `"true"` enables it. Otherwise `/api/mcp` returns **404**. |
| `HOMEPAGE_MCP_TOKEN` | Bearer token, accepted as `Authorization: Bearer <t>` or `X-Homepage-MCP-Token: <t>`, compared by SHA-256 digest. Under **32 characters** → every request gets 500 and an error is logged. Docs: required when Homepage auth is off. |
| `HOMEPAGE_MCP_ALLOW_WRITE` | Only `"true"` enables `write_config_file`, `add_service`, `add_info_widget`. Default off; those tools then answer "Writing is disabled". |

No other `HOMEPAGE_MCP_*` variable and no `settings.yaml` key exist in that
source file.

**Request handling** (source:
[`src/pages/api/mcp/index.js`](https://github.com/gethomepage/homepage/blob/v2.4.0/src/pages/api/mcp/index.js),
[`src/middleware.js`](https://github.com/gethomepage/homepage/blob/v2.4.0/src/middleware.js)):

- Order: disabled → 404; method other than `POST` → 405; token shorter than
  32 → 500; no valid token **and** no Homepage session → 401; else JSON-RPC.
- Transport: JSON-RPC over `POST`, answered with plain JSON (a notification
  gets 202). No SSE stream; a `GET` gets 405. Protocol version `2025-11-25`.
- With `HOMEPAGE_AUTH_ENABLED=true` the middleware skips the sign-in redirect
  for `/api/mcp` only; the handler then accepts the token **or** a signed-in
  (OIDC) session cookie.
- The `HOMEPAGE_ALLOWED_HOSTS` Host check runs in the middleware **before**
  that, so it applies to `/api/mcp` too. Our base already sets it to the
  Tailscale host plus the pod IP.
- Read tools: `list_config_files`, `read_config_file`, `validate_config_file`,
  `homepage_docs`; resources `homepage://config/<file>`. Files covered:
  the YAML configs, `custom.css`, `custom.js`.
- `read_config_file` returns the file as written (`readFileSync`). The docs
  warn the token "grants read access to every configured service
  credential": any key written inline in `services.yaml` / `widgets.yaml` is
  readable; `{{HOMEPAGE_VAR_*}}` / `{{HOMEPAGE_FILE_*}}` placeholders are not
  expanded by this code path (read from source, not tested).
- Docs: claude.ai "Add custom connector" does not work (it needs OAuth and
  cannot send the token); Claude Desktop goes through `mcp-remote`.

**Our mounts.** Every config file is a `subPath` mount of the `homepage`
ConfigMap, which Kubernetes mounts read-only. A write tool would fail on the
filesystem, and a successful write would be undone by Argo CD anyway
(ADR-033). Write mode has no use here.

**Reloader.** The base Deployment reads Secrets `homepage-auth` and
`homepage-oidc` and ConfigMaps `homepage` (subPath mounts) and
`homepage-public` (env). Its only annotation is
`secret.reloader.stakater.com/reload: "homepage-oidc"`: `homepage-auth` and
both ConfigMaps are missing, a pre-existing ADR-015 gap that this ADR does not
fix (Decision, answer 3). The gap matters to the consumer: its overlay patches
ConfigMap `homepage`, and subPath mounts never pick up a ConfigMap change
without a rollout. `homepage` is in Reloader's watched namespaces (ADR-015).

**Exposure.** The Ingress is the Terraform-owned Tailscale Ingress
(`terraform/homepage.tf`), tailnet-only; there is no public route.

## Options

### A. Enable MCP in the base for every consumer

Add the three variables and a `homepage-mcp` SopsSecret to
`argocd/apps/homepage/`.

- Cost: every consumer of the public module gets an authenticated config-read
  API they did not ask for. The token would be one more SopsSecret encrypted
  to **this** repo's recipients, which other consumers cannot decrypt, so
  their sync breaks or they must override it. That is a consumer-specific
  choice in the base, which ADR-034 and ADR-040's neutrality goal rule out.
- Rules out: "a module default is byte-identical for a consumer that sets
  nothing".

**Rejected.**

### B. Base unchanged; the consumer enables MCP in its own overlay

`homelab-infra` adds to `terraform-k8s/overlay/homepage/`:

1. `sopssecret-homepage-mcp.enc.yaml`: SopsSecret `homepage-mcp`, key
   `HOMEPAGE_MCP_TOKEN`, encrypted with the consumer's `.sops.yaml`, sync wave
   `-1` and `Replace=true` like `homepage-auth`.
2. A strategic-merge patch on Deployment `homepage`: env
   `HOMEPAGE_MCP_ENABLED="true"`, `HOMEPAGE_MCP_TOKEN` from
   `secretKeyRef homepage-mcp/HOMEPAGE_MCP_TOKEN` (not optional), and the
   Reloader annotations set to every Secret and ConfigMap the pod reads, `homepage-mcp` included.

- Benefit: no change and no release of this repo; works on `ref=v0.15.0`
  today. The token never leaves the consumer repo. Other consumers are
  untouched.
- Cost: the consumer's annotation patch **replaces** the base value, so it
  copies the full lists of Secrets and ConfigMaps and silently drops anything the base
  adds later. Each `ref` bump must re-check it (rollout step 6). The env
  names and the patch are knowledge the consumer keeps in sync with
  upstream on its own.
- Cost: the sops-secrets-operator must be able to decrypt the consumer's
  file. It already decrypts the consumer's other SopsSecrets on this cluster,
  so its age key is a recipient; a new consumer has to check that.

### C. Base ships an off-by-default mechanism

**C1, optional secret refs in the base Deployment.** Add
`HOMEPAGE_MCP_ENABLED` and `HOMEPAGE_MCP_TOKEN` as `secretKeyRef` with
`optional: true` to a Secret `homepage-mcp`, and `homepage-mcp` to the
Reloader list. MCP turns on when a consumer creates that Secret with both
keys.

- Benefit: the consumer writes only a SopsSecret; Reloader list owned by the
  base.
- Cost: the rendered base changes for every consumer (behaviour does not).
  The feature switch is "a Secret happens to exist", which is invisible when
  reading the Deployment and easy to trigger by accident. Needs a module
  release and a `ref` bump.

**C2, kustomize Component.** Add `argocd/apps/homepage/components/mcp/`
(`kind: Component`, not listed in the base `kustomization.yaml`) holding the
Deployment patch from B: env, `secretKeyRef homepage-mcp`, the full Reloader
list. A consumer adds one `components:` line pointing at it (remote URL with
the same `ref`) plus its own `homepage-mcp` SopsSecret.

- Benefit: the base output is byte-identical; the env names and the Reloader
  list live next to the Deployment they patch, so a base change updates both
  together. Reusable by any consumer.
- Cost: a new public interface (Secret name `homepage-mcp`, key
  `HOMEPAGE_MCP_TOKEN`) to keep stable; a module release and `ref` bump; CI
  (`check-homepage-manifests`) has to build the base with and without the
  component. Remote `components:` URLs through Argo CD's bundled kustomize are
  **not yet verified** here (test plan).

## Decision

Owner's answers, 2026-12-10, recorded here. They are answers to the open
questions, not acceptance of the ADR: acceptance waits for the k3d checks
(answer 4).

1. **C2: an off-by-default kustomize Component in this repo.** Add
   `argocd/apps/homepage/components/mcp/` (`kind: Component`). The base
   `kustomization.yaml` does not list it, so a consumer that does nothing gets
   byte-identical manifests. The component patches Deployment `homepage`:
   - env `HOMEPAGE_MCP_ENABLED="true"`;
   - env `HOMEPAGE_MCP_TOKEN` from `secretKeyRef` Secret `homepage-mcp`, key
     `HOMEPAGE_MCP_TOKEN`, not optional (a missing Secret fails the pod
     instead of silently serving 401s);
   - the Reloader annotations with the full lists (below).

   The component ships **no** Secret. The contract for consumers is the
   Secret name `homepage-mcp` and the key `HOMEPAGE_MCP_TOKEN`; changing
   either is a breaking change of the module. A consumer opts in with one
   `components:` line (remote URL, same `ref` as the base) and its own
   SopsSecret. B is the fallback if a remote component does not work through
   Argo CD (answer 4).
2. **Read-only.** Neither the component nor the consumer sets
   `HOMEPAGE_MCP_ALLOW_WRITE`. The mounts are read-only, and config changes
   go through Git (ADR-033).
3. **The ADR-015 gap in the base is fixed in a separate PR**, before or
   independently of the MCP implementation: base annotations
   `secret.reloader.stakater.com/reload: "homepage-auth,homepage-oidc"` and
   `configmap.reloader.stakater.com/reload: "homepage,homepage-public"`.
4. **The unverified facts are checked on k3d before acceptance** (test plan
   steps 1, 6 and 7).

The rest of the decision:

- **Token** (ADR-005): one key `HOMEPAGE_MCP_TOKEN` in SopsSecret
  `homepage-mcp` in the consumer repo, ≥ 32 characters
  (`openssl rand -base64 32` gives 44). Never in a ConfigMap, a patch literal
  or Terraform. This repo keeps no token: the k3d proof uses a throwaway
  test token. Clients hold the token in their own secret store (e.g. the
  LiteLLM gateway's, if ADR-047 lands).
- **Reloader** (ADR-015): with the component, the Deployment's annotations
  list every Secret and ConfigMap the pod reads:
  `secret.reloader.stakater.com/reload: "homepage-auth,homepage-oidc,homepage-mcp"`
  and `configmap.reloader.stakater.com/reload: "homepage,homepage-public"`.
  The component replaces the base value, so it carries the whole list; the
  list lives in this repo next to the base and changes together with it.
  `homepage` is already watched; no Reloader change.
- **CI:** `check-homepage-manifests` builds the base alone and the base with
  the component.
- **Database:** none; MCP reads only the config files.
- **Access path.** Tailnet-only Ingress; the `HOMEPAGE_ALLOWED_HOSTS` Host
  check applies; a token or an OIDC session is required. No public route and
  no new Ingress.
- **OIDC / Pocket ID** evaluated: no new group or client. Humans keep the
  existing `homepage` OIDC login, which also authorises `/api/mcp` from a
  browser session. Agents cannot do that login, so the bearer token is their
  path. The token is one shared credential, not per-user; per-client tokens
  are not supported upstream at v2.4.0.

## Consequences

- Anyone on the tailnet with the token can read every Homepage config file
  of the consumer, including any credential written inline in
  `services.yaml` / `widgets.yaml`. Keep credentials in
  `{{HOMEPAGE_VAR_*}}` placeholders, not inline, before turning MCP on
  (test plan step 7 proves they are not expanded).
- Rotating the token: change the SopsSecret in the consumer repo; Reloader
  restarts the pod; update each client.
- The module gains a public interface (`components/mcp`, Secret
  `homepage-mcp`, key `HOMEPAGE_MCP_TOKEN`) that the release notes must
  document and that cannot be renamed without a breaking release.
- A consumer bumps one `ref` for both the base and the component; mixing refs
  is not supported.
- claude.ai custom connectors cannot use it (OAuth only, per upstream docs);
  Claude Code / `mcp-remote` / an MCP gateway with a static header can.
- Upstream may change the MCP surface; the image pin (v2.4.0) protects
  until someone bumps it. A bump re-reads the MCP docs.
- **MCP needs the OIDC client Secret.** With `HOMEPAGE_AUTH_ENABLED=true`,
  Homepage 2.4.0 answers **every** request to `/api/mcp` with a 500 (GET
  included) when `HOMEPAGE_OIDC_CLIENT_ID` / `HOMEPAGE_OIDC_CLIENT_SECRET` are
  missing. The error is `OIDC auth is enabled but required settings are
  missing` (verified on k3d, see Test results). The base reads that Secret as
  `optional: true`, and Pocket ID creates it, so the consumer must have a
  healthy `homepage-oidc` before it enables the component.
- **The repository is private.** `gh repo view vymarkov/k8s-homelab` reports
  `PRIVATE` (checked 2026-12-10), although ADR-034 describes the module as a
  public repo. Argo CD cannot read `https://github.com/vymarkov/k8s-homelab`
  without a read credential (`repository not found`, verified on k3d). Until
  the repo is public, the remote bases in the consumer overlay and the
  component need a read credential in Argo CD. How the production consumer
  path reads the repo is not verified here.
- Consumers that do not include the component see no change.

## Consumer rollout (homelab-infra)

This needs a release of this repo that contains `components/mcp` (and the
separate ADR-015 fix). The tag is unassigned until that release; `vX.Y.Z`
below stands for it. The formal plan is
[docs/rollouts/ADR-050-homepage-mcp.md](../rollouts/ADR-050-homepage-mcp.md)
(part of [PR #187](https://github.com/vymarkov/k8s-homelab/pull/187)); this is
the outline.

1. Generate a token: `openssl rand -base64 32`. Do not paste it anywhere but
   the next step.
2. In `homelab-infra`, add
   `terraform-k8s/overlay/homepage/sopssecret-homepage-mcp.enc.yaml`
   (`SopsSecret` `homepage-mcp`, namespace `homepage`, annotations
   `argocd.argoproj.io/sync-wave: "-1"`,
   `argocd.argoproj.io/sync-options: Replace=true`, key `HOMEPAGE_MCP_TOKEN`)
   and encrypt it with that repo's `.sops.yaml`. The sops-secrets-operator's
   age key must be a recipient (it already decrypts that repo's other
   SopsSecrets).
3. In the overlay's `kustomization.yaml`: bump the base `ref` from `v0.15.0`
   to `vX.Y.Z`, add the SopsSecret to `resources`, and add

   ```yaml
   components:
     - https://github.com/vymarkov/k8s-homelab//argocd/apps/homepage/components/mcp?ref=vX.Y.Z
   ```

4. Before the PR: `kustomize build terraform-k8s/overlay/homepage` shows both
   env entries, both Reloader annotations with `homepage-mcp`, the
   SopsSecret, the consumer's ConfigMap patch still applied, and no
   `HOMEPAGE_MCP_ALLOW_WRITE`.
5. Merge; Argo CD syncs `app-homepage` from the overlay (the
   `argocd_app_source_overrides` wiring already exists, no Terraform change).
   Verify from a tailnet host:
   - `curl -s -o /dev/null -w '%{http_code}' -X POST https://homepage.<tailnet>.ts.net/api/mcp`
     → `401` (was `404`).
   - With `-H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json'
     -d '{"jsonrpc":"2.0","id":1,"method":"tools/list"}'` → `200`, tool list.
   - `tools/call` `write_config_file` → "Writing is disabled".
   - Stop if the pod is not Ready (Secret missing), the response is `500`
     (token too short), or Argo reports a kustomize build error.
6. Rollback: remove the `components:` line and the SopsSecret (or revert the
   commit); `/api/mcp` returns `404` again. Nothing to migrate. Reverting the
   `ref` bump is independent and only needed if the release itself misbehaves.

## Open questions for the owner

None. Answers of 2026-12-10 are recorded in Decision.

## Test plan

On the reused k3d sandbox (`testing-app-changes`), with a throwaway local
overlay that consumes `argocd/apps/homepage` and the component the way
`homelab-infra` will. Steps 1, 6 and 7 are required **before acceptance**
(owner answer 4); the rest proves the implementation.

1. **Remote component through Argo CD:** an Argo Application whose overlay
   uses `components:` with the remote URL at the branch ref syncs without a
   kustomize error and renders the env and annotations. Record the kustomize
   version Argo CD runs. If it fails, the ADR falls back to B and returns to
   the owner.
2. Base only: `kustomize build argocd/apps/homepage` is unchanged by the
   component's presence; `POST /api/mcp` → `404`.
3. Base + component + test token (≥ 32 chars) in a SopsSecret: `POST` without
   a token → `401`; `GET` → `405`; `POST` with the token `tools/list` →
   `200`; `write_config_file` → "Writing is disabled"; a wrong `Host` →
   `400`.
4. Component without the Secret: the pod does not start
   (`CreateContainerConfigError`), the old ReplicaSet keeps serving.
5. Token shorter than 32 characters → `500` and the log line.
6. Rotate the token in the SopsSecret → Reloader rolls the pod; the old token
   gets `401`. Change the overlay's ConfigMap patch → Reloader rolls the pod.
7. **Placeholders:** with `{{HOMEPAGE_VAR_TEST}}` in `services.yaml` and
   `HOMEPAGE_VAR_TEST` set, `read_config_file services.yaml` returns the
   placeholder, not the value.

### Test results (2026-12-10, sandbox `homelab-sandbox-104`, k3d `homelab-sandbox`)

Setup: Argo CD chart 9.3.7 and Reloader chart 2.2.18 with
`argocd/platform/reloader/values.yaml` (its namespaces created empty). An Argo
`Application` syncs `test/homepage-mcp-overlay` at `test/adr-050-remote`, which
uses the remote base and the remote component with the `repo//path` form.
Test-only Secrets and ConfigMap were created by hand, since the overlay drops
the SopsSecret and SOPS is absent: `homepage-auth`, `homepage-public`,
`homepage-mcp` (random token, 44 characters) and `homepage-oidc` (fake values).

| Step | Result |
| --- | --- |
| 1. Remote `components:` through Argo CD | PASS. `Synced / Healthy`; repo-server kustomize v5.7.0; the live Deployment carries `HOMEPAGE_MCP_ENABLED`, `HOMEPAGE_MCP_TOKEN` from `homepage-mcp`, and both Reloader annotations. |
| 3. Auth and method checks (run with step 7) | PASS. No token 401; GET 405; wrong Host 400; token `tools/list` 200; `write_config_file` returns "Writing is disabled". |
| 6. Rotation rolls the pod | PASS. Reloader restarted the pod after the token changed; old token 401, new 200. The ConfigMap-patch reload was not run. |
| 7. Placeholders not expanded | PASS. `read_config_file services.yaml` returns `{{HOMEPAGE_VAR_TEST}}`; the test value `adr050-secret-marker-value` does not appear. |

Not run in that run: step 2 (base-only 404), step 4 (missing Secret), step 5
(token under 32 characters) and the ConfigMap-patch reload. Those gaps were
closed by the implementation run below.

### Test results (2026-12-10, sandbox `homelab-sandbox-105`, PR #187)

Setup: the reused k3d `homelab-sandbox` with the Argo root pointed at
`feat/adr-050-homepage-mcp-component`; a gitignored `app-homepage` source
override then synced `test/homepage-mcp-overlay` from the throwaway branch
`test/adr-050-sandbox`, which consumes the remote base and the remote component
with the `repo//path` form and its own token Secret. Note: the sandbox
operator could not decrypt a SopsSecret encrypted with the repo age key, so
that run delivered the throwaway token as a plain (non-SOPS) Secret — the
SOPS delivery path itself was not exercised there; it is covered by the
consumer prerequisite in the rollout plan.

| Step | Result |
| --- | --- |
| 2. Base only, root on the branch | PASS. The base Deployment did not roll (generation unchanged), had no `HOMEPAGE_MCP_*` env, and `/api/mcp` returned `404`. |
| 1. Remote `components:` through Argo CD | PASS. `Synced / Healthy`; both env entries, the token `secretKeyRef` and both Reloader annotations appeared. |
| 3. Auth, method, host | PASS. 401 without token, GET 405, `tools/list` 200, "Writing is disabled", wrong Host 400. |
| 7. Placeholders | PASS. `{{HOMEPAGE_VAR_TEST}}` stayed literal; the marker value did not appear. |
| 6. Rotation and ConfigMap reload | PASS. Git-driven token rotation rolled the pod (old 401, new 200), and a ConfigMap patch change also rolled it. |
| 5. Token under 32 characters | PASS. `500`, "MCP token is misconfigured"; the proper token restored `200`. |
| 4. Component without the Secret | PASS. The new pod was `CreateContainerConfigError` while the old pod kept serving. |
| Rollback | PASS. Back to the base: `404`, no `HOMEPAGE_MCP_*`, no `homepage-mcp` Secret, hosts unchanged. |

Live evidence: the "Live proof (k3d homelab-sandbox-105)" comment on
[PR #187](https://github.com/vymarkov/k8s-homelab/pull/187); the static guard
and the byte-identical base output are in the same PR.
