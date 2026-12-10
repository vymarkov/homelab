# ADR-050: Homepage MCP server is a consumer opt-in, off in the base

- Status: Proposed
- Date: 2026-12-10
- Deciders: owner
- Related:
  - [ADR-013](ADR-013-homepage-dashboard.md) (Homepage as the lab dashboard)
  - [ADR-005](ADR-005-sops-in-cluster.md) (the MCP token is a `SopsSecret`)
  - [ADR-015](ADR-015-stakater-reloader.md) (Reloader annotation lists every
    Secret the Deployment reads; `homepage` is a watched namespace)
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
fix (open question 3). The gap matters to the consumer: its overlay patches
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

**Pending the owner's answers** to the open questions below. Nothing here is
decided until then. The agent recommends:

- **Where (question 1): B** now; revisit **C2** if a second consumer wants
  MCP or the Reloader-list copy bites at a `ref` bump. The base
  `argocd/apps/homepage/` stays without MCP; the consumer (`homelab-infra`)
  enables it in its overlay. This ADR changes no manifest in this repo.
- **Writes (question 2): read-only.** `HOMEPAGE_MCP_ALLOW_WRITE` stays unset:
  the mounts are read-only, and config changes go through Git (ADR-033).

Whichever option is chosen, these hold:

- **Token** (ADR-005): one key `HOMEPAGE_MCP_TOKEN` in SopsSecret
  `homepage-mcp` in the consumer repo, ≥ 32 characters
  (`openssl rand -base64 32` gives 44). Never in a ConfigMap, a patch literal
  or Terraform. Clients hold it in their own secret store (e.g. the LiteLLM
  gateway's, if ADR-047 lands).
- **Reloader** (ADR-015): the Deployment's annotations list every Secret and
  ConfigMap the pod reads:
  `secret.reloader.stakater.com/reload: "homepage-auth,homepage-oidc,homepage-mcp"`
  and `configmap.reloader.stakater.com/reload: "homepage,homepage-public"`.
  In B the consumer patch sets both values (it replaces the base value, so it
  carries the whole list). `homepage` is already watched; no Reloader change.
- **Database:** none; MCP reads only the config files.
- **Access path.** Tailnet-only Ingress; `HOMEPAGE_ALLOWED_HOSTS` Host check
  applies; token or OIDC session required. No public route and no new
  Ingress.
- **OIDC / Pocket ID** evaluated: no new group or client. Humans keep the
  existing `homepage` OIDC login, which also authorises `/api/mcp` from a
  browser session. Agents cannot do that login, so the bearer token is their
  path. The token is one shared credential, not per-user; per-client tokens
  are not supported upstream at v2.4.0.

## Consequences

- Anyone on the tailnet with the token can read every Homepage config file
  of the consumer, including any credential written inline in
  `services.yaml` / `widgets.yaml`. Keep credentials in
  `{{HOMEPAGE_VAR_*}}` placeholders, not inline, before turning MCP on.
- Rotating the token: change the SopsSecret in the consumer repo; Reloader
  restarts the pod; update each client.
- At every `ref` bump of the base, the consumer re-checks that its
  Deployment patch still matches the base (annotation list, env names).
- claude.ai custom connectors cannot use it (OAuth only, per upstream docs);
  Claude Code / `mcp-remote` / an MCP gateway with a static header can.
- Upstream may change the MCP surface; the image pin (v2.4.0) protects
  until someone bumps it. A bump re-reads the MCP docs.
- Nothing changes for other consumers of the module.

## Consumer rollout (homelab-infra)

No release of this repo is needed; it stays on `ref=v0.15.0`. A formal
`docs/rollouts/` plan (PR #182) applies to implementations in this repo; under
B there is none, so the steps live here and in the `homelab-infra` PR.

1. Generate a token: `openssl rand -base64 32`. Do not paste it anywhere but
   the next step.
2. In `homelab-infra`, add
   `terraform-k8s/overlay/homepage/sopssecret-homepage-mcp.enc.yaml`
   (`SopsSecret` `homepage-mcp`, namespace `homepage`, annotations
   `argocd.argoproj.io/sync-wave: "-1"`,
   `argocd.argoproj.io/sync-options: Replace=true`, key `HOMEPAGE_MCP_TOKEN`)
   and encrypt it with that repo's `.sops.yaml`.
3. In the same overlay's `kustomization.yaml`, add the file to `resources`
   and a patch:

   ```yaml
   - target: { kind: Deployment, name: homepage, namespace: homepage }
     patch: |-
       apiVersion: apps/v1
       kind: Deployment
       metadata:
         name: homepage
         namespace: homepage
         annotations:
           secret.reloader.stakater.com/reload: "homepage-auth,homepage-oidc,homepage-mcp"
           configmap.reloader.stakater.com/reload: "homepage,homepage-public"
       spec:
         template:
           spec:
             containers:
               - name: homepage
                 env:
                   - name: HOMEPAGE_MCP_ENABLED
                     value: "true"
                   - name: HOMEPAGE_MCP_TOKEN
                     valueFrom:
                       secretKeyRef:
                         name: homepage-mcp
                         key: HOMEPAGE_MCP_TOKEN
   ```

4. Before the PR: `kustomize build terraform-k8s/overlay/homepage` shows both
   env entries, both annotations and the SopsSecret, and no
   `HOMEPAGE_MCP_ALLOW_WRITE`.
5. Merge; Argo CD syncs `app-homepage` from the overlay (the
   `argocd_app_source_overrides` wiring already exists, no Terraform change).
   Verify (from a tailnet host):
   - `curl -s -o /dev/null -w '%{http_code}' -X POST https://homepage.<tailnet>.ts.net/api/mcp`
     → `401` (was `404`).
   - With `-H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json'
     -d '{"jsonrpc":"2.0","id":1,"method":"tools/list"}'` → `200`, tool list.
   - `tools/call` `write_config_file` → "Writing is disabled".
   - Stop if the pod is not Ready or the response is `500` (token too short).
6. At each later `ref` bump: diff the base Deployment's Reloader annotation
   and env against the patch.
7. Rollback: revert the `homelab-infra` commit; Argo removes the env and the
   Secret; `/api/mcp` returns `404` again. Nothing to migrate.

## Open questions for the owner

1. Where does the opt-in live?
   - A: in the base for everyone — breaks consumer neutrality (ADR-034) and
     needs a token other consumers cannot decrypt.
   - B: consumer overlay only — no release; the consumer copies the Reloader
     list and re-checks it at each `ref` bump.
   - C2: off-by-default kustomize Component in this repo — one-line opt-in and
     the Reloader list stays with the base; costs a public interface, a
     release, a CI build and an unverified remote-component path.
   - Something else: <owner's answer>
   - Recommendation: **B**, because one consumer needs it, it ships today on
     `v0.15.0`, and the module stays untouched; move to C2 when a second
     consumer appears.
2. Read-only or allow writes?
   - A: read-only (`HOMEPAGE_MCP_ALLOW_WRITE` unset) — agents cannot add a
     tile themselves; every config change is a Git PR the owner merges.
   - B: allow writes — fails anyway on the read-only ConfigMap mounts; making
     it work needs a writable volume, which Argo would overwrite (ADR-033),
     and lets a token holder change `custom.js` (script in every visitor's
     browser).
   - Something else: <owner's answer>
   - Recommendation: A, because writes cannot work with GitOps-owned config.
3. The base Deployment's Reloader annotations omit `homepage-auth` and both
   ConfigMaps (`homepage`, `homepage-public`) — an ADR-015 gap, separate from
   MCP.
   - A: fix it in this repo in a separate small PR — costs a release and a
     `ref` bump for the consumer; then the consumer patch only repeats the
     fixed list.
   - B: leave the base as is; only the consumer patch carries the full lists
     — other consumers keep the gap.
   - Something else: <owner's answer>
   - Recommendation: A, because every consumer has the gap; the consumer
     patch carries the full lists in the meantime.
4. Facts not yet verified (to be proven in the test plan, or the owner
   accepts the risk):
   - A: verify both on k3d before acceptance — the time of a sandbox run.
   - B: accept the ADR now, verify during implementation — a surprise may
     reopen it.
   - Something else: <owner's answer>
   - Recommendation: A. The facts: `{{HOMEPAGE_VAR_*}}` placeholders stay
     unexpanded in `read_config_file` (read from source only); Argo CD's
     bundled kustomize resolves a remote `components:` URL (matters only for
     C2).

## Test plan

Under B nothing changes in this repo, so the proof is on the reused k3d
sandbox with a throwaway local overlay that consumes `argocd/apps/homepage`
the way `homelab-infra` does (`testing-app-changes`):

1. Base only: `kustomize build argocd/apps/homepage` is unchanged;
   `POST /api/mcp` → `404`.
2. Overlay with a test token (≥ 32 chars) in a SopsSecret: the pod restarts
   (Reloader); `POST` without a token → `401`; `GET` → `405`; `POST` with the
   token `tools/list` → `200`; `write_config_file` → "Writing is disabled";
   a request with a wrong `Host` → `400`.
3. Token shorter than 32 characters → `500` and the log line (guards the
   SopsSecret value).
4. Rotate the token in the SopsSecret → Reloader rolls the pod; the old token
   gets `401`. Change the overlay's ConfigMap patch → Reloader rolls the pod.
5. With a `{{HOMEPAGE_VAR_TEST}}` placeholder in `services.yaml` and
   `HOMEPAGE_VAR_TEST` set: `read_config_file services.yaml` returns the
   placeholder, not the value.
6. If C2 is chosen instead: same steps with `components:` pointing at the
   remote URL on the branch, proving Argo CD's kustomize resolves a remote
   component.
