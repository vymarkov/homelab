# ADR-058: Run Playwright MCP in the cluster behind the LiteLLM MCP gateway

- Status: Accepted (owner, 2026-12-30)
- Date: 2026-12-30
- Deciders: owner
- Related:
  - [ADR-047](ADR-047-litellm-gateway.md) (LiteLLM MCP gateway, D13; the only intended client of this service)
  - [ADR-002](ADR-002-argocd-gitops-minimal-terraform.md) (Argo CD is the app path)
  - [ADR-015](ADR-015-stakater-reloader.md) (Reloader; nothing to watch, see decision 7)
  - [ADR-019](ADR-019-shared-platform-namespaces.md) (`platform-apps`, shared-namespace rules, NetworkPolicy off)
  - [ADR-023](ADR-023-mailpit-k3d.md) (Mailpit: an in-cluster page this browser can read)
  - [ADR-026](ADR-026-verdaccio-npm-registry.md) (per-profile overlays and `valueFiles`)
  - [ADR-040](ADR-040-consumer-overlay-values.md) (consumer values)
  - [ADR-050](ADR-050-homepage-mcp-consumer-opt-in.md) (precedent: an MCP server is opt-in, not on for everyone)
  - [ADR-056](ADR-056-jellyfin.md) (the app-template values shape copied here)
  - [ADR-057](ADR-057-plex-media-server.md) (prod node size and PodSecurity facts, F9)

## Context

Agents that use the cluster's LiteLLM gateway have no browser. Today a browser
MCP exists only on a workstation: `.cursor/mcp.json` starts
`@playwright/mcp@0.0.83 --headless --isolated` as a local process. Nothing in
GitOps runs a browser (no Playwright, Browserless or Chrome service in
`argocd/`, `terraform/` or `helm/`).

Owner intake (2026-12-30):

1. **Product:** Microsoft Playwright MCP from its official image, not
   Browserless.
2. **Reachability:** ClusterIP only. Agents use it through the existing LiteLLM
   `/mcp` endpoint. No Tailscale Ingress and no new certificate.
3. **Trust:** Playwright MCP has no inbound HTTP authentication, and the owner
   accepts that. The LiteLLM key is the gate for agents. Any pod in the cluster
   can still open `/mcp` directly.

### Findings (checked 2026-12-30)

- **F1. Edition.** Playwright MCP is Apache-2.0 with no paid tier
  ([package.json at v0.0.88](https://github.com/microsoft/playwright-mcp/blob/v0.0.88/package.json)).
  The LiteLLM MCP gateway is in the open-source tier (ADR-047 Findings). There
  is no edition gate.
- **F2. Image.** `mcr.microsoft.com/playwright/mcp:v0.0.88` (released
  2026-12-17), index digest
  `sha256:e2b408bd18452f9fcdbdda0d00c8377c430aaa6525cdc647e06557e4ec240fd3`,
  `linux/amd64` and `linux/arm64`, about 1.6 GB on disk. The entrypoint is
  `tini` + `node /app/cli.js --headless --browser chromium --no-sandbox`, so
  Kubernetes `args` only add flags. It runs as user `node` (uid 1000), and its
  working directory `/home/node` must be writable
  ([Dockerfile](https://github.com/microsoft/playwright-mcp/blob/v0.0.88/Dockerfile)).
  Microsoft publishes no Helm chart.
- **F3. The Host check includes the port.** The server compares the whole
  `Host` header with `--allowed-hosts`
  (`installHttpTransport` in `playwright-core` `1.67.0-alpha-2026-12-17`, the
  version v0.0.88 pins). `<service DNS name>:8931` is accepted; the same name
  without the port gets `403`. A list given explicitly replaces the localhost
  defaults.
- **F4. No health endpoint.** With an allowed host, `GET /mcp` and `GET /`
  return `400`. With the pod IP as host, which is what a kubelet HTTP probe
  sends, they return `403`.
- **F5. Sessions live in the process.** With `--isolated`,
  `playwright-core` `1.67.0-alpha-2026-12-17` sets `useSharedBrowser` and
  launches one Chromium; each MCP session gets its own
  `browser.newContext` (`lib/coreBundle.js` in that package). Profiles stay
  in memory. An unknown session id gets `404`. The default headless idle
  timeout is one hour (`--idle-timeout`; `defaultIdleTimeout = 60 * 60 * 1e3`).
  Isolated launch ownership is `"own"`, so that timer runs. On idle it closes
  that session's context, not the shared browser. `BrowserBackend` listens for
  the context `close` event and marks itself disconnected. A later tool call
  still runs, then that backend disposes itself. The source does not create a
  replacement context for the same backend. What the client then sees, and
  whether a new MCP session is required, is T5.
- **F6. One tool is remote code execution.** The default set has 25 tools. The
  README describes `browser_run_code_unsafe` as "executes arbitrary JavaScript
  in the Playwright server process and is RCE-equivalent". It also states
  "Playwright MCP is **not** a security boundary", and that
  `--allowed-origins` / `--blocked-origins` are not one either
  ([README](https://github.com/microsoft/playwright-mcp/blob/v0.0.88/README.md)).
  `file://` navigation is blocked by default.
- **F7. LiteLLM side.** The pin is `v1.113.0`, chart `litellm-helm` `1.110.4`.
  `auth_type: none` is the documented setting for an upstream that "relies on
  network-level access control"
  ([MCP auth](https://docs.litellm.ai/docs/mcp_authentication)).
  `disallowed_tools` hides named tools
  ([MCP permissions](https://docs.litellm.ai/docs/mcp_control)); as with
  `allowed_tools`, it is a filter at the gateway, not authorization (ADR-047).
  A client that sends no `Mcp-Session-Id` gets a fresh upstream session for
  every call ([MCP docs](https://docs.litellm.ai/docs/mcp)).
  The same permissions page documents per-key
  `object_permission.mcp_servers` and `mcp_tool_permissions`.
  `allow_all_keys: true` marks a server public to every key. In `v1.113.0`
  that public mark overrides a key's own MCP list unless
  `general_settings.mcp_allow_all_keys_respects_mcp_scope` is true; the
  default is false (`mcp_server_manager.py` at tag `v1.113.0`). The four
  existing servers already set `allow_all_keys: true`, and this repo does not
  set that general flag. A stateful gateway session idle for 30 minutes is
  eligible for cleanup; the cleanup loop sleeps 30 minutes between passes.
  One owner may hold 100 stateful sessions. At that cap LiteLLM first
  terminates that owner's oldest idle sessions; if every session is in
  flight, the new `initialize` gets `429`
  (`server.py` at tag `v1.113.0`). For protocol versions other than
  `2026-07-28`, `tools/list` waits on `subscriptions.wait_initialized`
  (`server.py` at tag `v1.113.0`).
- **F8. LiteLLM session bugs.**
  [#56014](https://github.com/BerriAI/litellm/issues/56014) (open): after the
  upstream loses a session, LiteLLM never re-initializes it, and every later
  call in that gateway session fails.
  [#50065](https://github.com/BerriAI/litellm/issues/50065): since v1.108.0
  `tools/list` can wait while LiteLLM connects to each upstream in turn.
  `v1.113.0` `subscriptions.py` prepares allowed servers with a sequential
  `await` and has no `_start_relays`. The fix
  ([PR #50109](https://github.com/BerriAI/litellm/pull/50109)) was merged on
  2026-12-23. `v1.113.0` was published 2026-12-08. Stable `v1.116.0`
  (2026-12-29) still has no `_start_relays`. `v1.117.0-rc.1` has it. A
  listing fails outright only when every server in scope fails
  (`catalog.py` at tag `v1.113.0`); one dead upstream is a delay and a
  missing tool set, not by itself a dead gateway. Whether that delay exceeds
  a client's timeout on this cluster is a Test plan gate.
- **F9. Timeouts collide.** LiteLLM's MCP client gives up after 60 s
  (`MCP_CLIENT_TIMEOUT`, default `60.0`, env `LITELLM_MCP_CLIENT_TIMEOUT`,
  `litellm/constants.py` at tag `v1.113.0`), and Playwright's navigation
  timeout is also 60 s.
- **F10. Prod cluster.** Workers have 2 vCPU and 8 GiB, and PodSecurity
  `baseline` is enforced (ADR-057 F9). Flannel does not enforce NetworkPolicy
  (ADR-019), and `network_policies_enabled` defaults to `false`.

**Local proof (2026-12-30, Docker, not Kubernetes).** Both pinned images ran on
one Docker network, with the Playwright container aliased to a Service DNS name.
It ran as uid 1000 with a read-only root filesystem, all capabilities dropped,
`no-new-privileges`, and a tmpfs on `/dev/shm`, `/home/node` and `/tmp`.

| Check | Result |
|---|---|
| Call through LiteLLM `/mcp` without a key | `401` |
| `tools/list` with a key | 24 tools named `playwright_mcp-browser_*`; `browser_run_code_unsafe` is absent and a direct call to it is refused |
| Navigate, then snapshot, in one gateway session | Works, also after 30 s idle |
| The same two calls without `Mcp-Session-Id` | The snapshot shows `about:blank`: the page is lost between calls |
| Snapshot from a second gateway session | `about:blank`: sessions do not see each other's page |
| Playwright container restarted | The old gateway session keeps failing with `Session terminated`; a new one works (F8) |
| Page that never answers, default timeouts | LiteLLM returns a bare `timeout` at 60 s |
| The same page with `--timeout-navigation=45000` | A Playwright error naming the URL at 45 s; a snapshot of the hung page then fails after 30 s; the next navigation works |
| Memory | 75 MiB idle, about 235 MiB with one simple page open |

## Options

### Product
- **A. Microsoft Playwright MCP, official image (chosen by the owner).** One
  container that speaks MCP over HTTP. Same tools as on the workstation. Cost:
  no inbound auth, no official chart.
- B. Browserless plus its MCP server. It has a token, but needs two services.
  The official chart needs Helm 4 and Kubernetes `>=1.35 <1.38`
  ([chart README](https://github.com/browserless/helm-charts),
  [Chart.yaml](https://github.com/browserless/helm-charts/blob/main/charts/browserless/Chart.yaml));
  this repo pins Helm 3.19.1. The license is SSPL-1.0 or commercial
  ([LICENSE](https://github.com/browserless/browserless/blob/main/LICENSE)).
  Open-source Browserless serves 8 of the MCP tools
  ([self-host MCP](https://docs.browserless.io/mcp/browserless-mcp-server/self-host-open-source)).
  Community Helm 3 charts exist but keep the two services and the license.
  **Rejected** by the owner; it is the fallback if a token on the browser
  becomes a requirement.
- C. `chrome-devtools-mcp`. The published client config starts it with `npx`
  ([README](https://github.com/ChromeDevTools/chrome-devtools-mcp/blob/main/README.md)),
  so a cluster service needs an extra stdio-to-HTTP bridge. **Rejected.**
- D. Steel Browser (Apache-2.0). A browser API, not an MCP server; its README
  says its ports have no authentication
  ([steel-browser](https://github.com/steel-dev/steel-browser)). It adds an
  adapter and fixes nothing. **Rejected.**
- E. Skyvern (AGPL-3.0) or Browser Use. Agent platforms that bring their own
  LLM loop, where we need only browser tools. **Rejected.**
- F. Docker MCP Toolkit. Built around Docker Desktop, not Kubernetes, and
  [`docker/mcp-gateway`](https://github.com/docker/mcp-gateway) is archived.
  **Rejected.**

### Where the browser runs
- **A. Its own Deployment and ClusterIP Service (chosen).** Its memory limit,
  restarts and crashes are separate from LiteLLM.
- B. A sidecar in the LiteLLM pod, as the Tailscale and Argo CD MCP servers.
  Loopback would close the unauthenticated port. But Chromium's memory would
  count against the gateway pod, a browser upgrade would restart the gateway
  for every agent, and code running in the browser container would share a
  network namespace with the other MCP sidecars. The sidecar pattern is for
  small npm processes (384 MiB limit). **Rejected.**

### Exposure and authentication
- **A. ClusterIP only, LiteLLM key as the gate (chosen by the owner).** Cost:
  any pod can use the browser without a key.
- B. Tailscale Ingress. It publishes an unauthenticated browser to the tailnet
  and uses one certificate. **Rejected.**
- C. An auth proxy in front of the server. It would close the in-cluster gap,
  at the cost of another container, a Secret and Reloader wiring. **Rejected**
  by the owner's trust choice; it can be added later without changing clients.

### Where the LiteLLM entry lives
- **A. In a `values-k3d.yaml` for LiteLLM, next to the row that enables the
  browser (chosen).** A cluster that runs LiteLLM without the browser gets no
  dead upstream.
- B. In LiteLLM's base values. One file less, but LiteLLM then lists an
  unreachable server wherever the browser is off. **Rejected.**

## Decision

1. **Product and trust (owner).** Run Microsoft Playwright MCP from the
   official image. It is reachable by ClusterIP only, and agents reach it only
   through LiteLLM `/mcp` with a LiteLLM key. The missing inbound
   authentication is accepted.
2. **Argo row `app-playwright-mcp`** in `argocd/config/features.yaml`: chart
   `app-template` **4.6.2** (as `app-jellyfin`), `valuesPath:
   argocd/apps/playwright-mcp`, `namespace: platform-apps`, `createNamespace:
   "false"`, `autoSync: "true"`, wave `10`, `enabled: "false"`. It has no
   `pocketIdClient`, `waitForCrds`, `secretsPath` or `homepage` key.
3. **Namespace `platform-apps`.** ADR-019 would send something other apps
   depend on to `platform-system`. This service follows LiteLLM instead
   (ADR-047 D14): LiteLLM is its only intended client, so the traffic stays in
   one namespace. Reloader also watches `platform-apps` and not
   `platform-system`, so a later ConfigMap or Secret needs no Reloader change.
   The service holds no secret that the shared namespace could expose.
4. **Workload.** One controller `main` with `forceRename: app-playwright-mcp`,
   `replicas: 1` (sessions live in the process, F5) and `strategy: Recreate`.
   - Image `mcr.microsoft.com/playwright/mcp:v0.0.88` with the digest from F2.
     It is bumped by hand, because Renovate does not read Argo values files
     (ADR-056 F9).
   - `args`, added to the image's entrypoint:

     ```yaml
     args:
       - --isolated
       - --port=8931
       - --host=0.0.0.0
       - --allowed-hosts=app-playwright-mcp.platform-apps.svc.cluster.local:8931
       - --timeout-navigation=45000
       - --output-max-size=10485760
     ```

     The port in `--allowed-hosts` is required (F3); `*` is not used. The
     navigation timeout stays below LiteLLM's 60 s (F9), so an agent gets an
     error that names the page. No extra `--caps`, and no
     `--allow-unrestricted-file-access`. `--output-max-size` turns on output
     eviction, 10 MiB per session (Amendment 2026-12-30).
   - Volumes: `emptyDir` at `/home/node` and `/tmp`, each with a `sizeLimit` of
     1 GiB, and no `/dev/shm` volume (Amendment 2026-12-30). In app-template
     these are `type: emptyDir` with `sizeLimit` beside it;
     `advanced.emptyDir` fails the schema. There is no PVC.
   - Security: uid/gid 1000 set as numbers (`runAsNonRoot` cannot verify the
     image's named user), `readOnlyRootFilesystem: true`,
     `allowPrivilegeEscalation: false`, all capabilities dropped,
     `seccompProfile: RuntimeDefault`, `automountServiceAccountToken: false`,
     `enableServiceLinks: false`. Own ServiceAccount, because app-template
     4.6.2 otherwise runs the pod as `default` (ADR-019). The values that
     render both the ServiceAccount and `serviceAccountName` as
     `app-playwright-mcp` are `serviceAccount.app-playwright-mcp: {}` plus
     `controllers.main.forceRename: app-playwright-mcp` (checked with
     `helm template`, Helm 3.19.1). `serviceAccount.main: {}` creates that
     ServiceAccount and leaves the pod on `main`.
   - Probes: `tcpSocket` on `8931` for startup, readiness and liveness (F4).
     They prove that the server listens, not that Chromium starts.
   - Requests `100m` CPU and `256Mi`, limits `2` CPU and `2Gi`, checked by T8
     (Amendment 2026-12-30). A memory limit is mandatory.
5. **Network path.** LiteLLM calls
   `http://app-playwright-mcp.platform-apps.svc.cluster.local:8931/mcp`. This is
   plain HTTP inside the cluster and nothing terminates TLS on this hop. Agents
   outside the cluster use LiteLLM's existing Tailscale Ingress over HTTPS.
6. **LiteLLM entry** in a new `argocd/apps/litellm/values-k3d.yaml`, attached
   with `valueFiles` on the `app-litellm` row in `features.k3d.yaml`:

   ```yaml
   proxy_config:
     mcp_servers:
       playwright_mcp:
         url: "http://app-playwright-mcp.platform-apps.svc.cluster.local:8931/mcp"
         transport: http
         auth_type: none
         allow_all_keys: true
         disallowed_tools: [browser_run_code_unsafe]
   ```

   Helm merges the map, so the four existing servers stay (checked with `helm
   template`). `browser_run_code_unsafe` is hidden because agents read
   untrusted pages and the tool is remote code execution (F6); the other 24
   tools stay. `allow_all_keys: true` matches the four existing servers.
   Per-key MCP lists already exist (F7); v1 does not turn on
   `mcp_allow_all_keys_respects_mcp_scope`, so every LiteLLM key sees these
   tools. The `litellm-config` ConfigMap is already in LiteLLM's Reloader
   annotation, and chart `litellm-helm` 1.110.4 also stamps
   `checksum/config` on the pod template (checked with `helm template`), so a
   config change restarts LiteLLM and drops open gateway sessions. T5 records
   the `Host` header LiteLLM sends. If it is not
   `app-playwright-mcp.platform-apps.svc.cluster.local:8931`, the
   implementation adds `static_headers.Host` with that value, the same
   escape hatch the Tailscale upstream already uses.
7. **Reloader (ADR-015): out of scope.** `helm template` (Helm 3.19.1,
   app-template 4.6.2, release `app-playwright-mcp`, including
   `serviceAccount.app-playwright-mcp: {}`) renders exactly
   `ServiceAccount`, `Service` and `Deployment`, all named
   `app-playwright-mcp`, and the Deployment `serviceAccountName` is
   `app-playwright-mcp`. The planned pod has no `env`, no `envFrom`, only the
   two `emptyDir` volumes (Amendment 2026-12-30), and **no reference to a
   Secret or ConfigMap**.
   There is nothing to watch, so there is no annotation. If a ConfigMap or
   Secret is added later, the annotation is added with it.
8. **Terraform.** No `playwright_mcp_enabled` flag, no Ingress and no
   `examples/` variable: Terraform owns no object the app needs. The one
   Terraform change is an allow rule in `terraform/network-policies.tf`, gated
   on `network_policies_enabled` alone. That is a deliberate exception to the
   file comment that per-app rules also need the app flag: this app has no
   Terraform flag. The implementation updates that comment. The rule admits
   TCP 8931 to pods labelled `app.kubernetes.io/instance: app-playwright-mcp`
   from pods labelled `app.kubernetes.io/instance: app-litellm` and
   `app.kubernetes.io/name: litellm` (the labels `check-litellm.sh` already
   asserts). Without it, turning NetworkPolicy on would cut LiteLLM off from
   the browser (default-deny in `platform-apps`).
9. **OIDC / Pocket ID: evaluated, not used.** Nobody logs in to this service
   and it has no UI. There is no group, client or `*-oidc` Secret, and no
   Homepage tile.
10. **Enablement.** `features.k3d.yaml` turns the row on, because LiteLLM is on
    there. Prod stays off: `features.prod.yaml` does not change. Enabling it
    elsewhere takes both halves: the `app-playwright-mcp` row and the LiteLLM
    entry of decision 6 in that cluster's values (ADR-040 for a consumer).
    Order: the browser pod is `Ready` first, then the LiteLLM entry. The
    reverse order points the gateway at a Service that is still pulling the
    image. Before prod enablement the owner also needs the T8 memory numbers
    and the T12 reachability list.
11. **Rollback.** There is no data and no legacy source, so no cutover.
    (1) Remove the LiteLLM entry. (2) Disable the row and wait until the
    Application is gone, because `selfHeal` restores objects deleted earlier.
    (3) Delete the Deployment, Service and ServiceAccount by hand. Step 3 is
    not optional: the ApplicationSet sets `preserveResourcesOnDeletion`, so a
    disabled row leaves the unauthenticated browser running.
12. **Workstation config is unchanged in v1.** `.cursor/mcp.json` and
    `docs/testing/ui-checks.md` keep `@playwright/mcp@0.0.83`. The cluster
    pin is `v0.0.88`. The skew is accepted for v1.

### Implementation touchpoints

- `scripts/check-features-overlays.sh`: add `app-playwright-mcp` to the k3d
  `allowed.json` list and to the matching `select(.name != …)` filters. The prod
  lists do not change.
- `scripts/check-litellm.sh`: the base render keeps its four `mcp_servers` keys.
  Add a second render with `values-k3d.yaml` that expects
  `argocd_mcp,cloudflare_mcp,openrouter_mcp,playwright_mcp,tailscale_mcp`, and
  assert the URL, `auth_type` and `disallowed_tools`. The script is not in CI
  today ([ADR-047 rollout](../rollouts/ADR-047-litellm-gateway.md)). The
  implementation PR wires it into `.github/workflows/helm-charts.yaml`.
- A `scripts/check-playwright-mcp.sh` in the style of `check-jellyfin.sh`, wired
  into `helm-charts.yaml`: object names, `serviceAccountName:
  app-playwright-mcp`, digest pin, no Secret or ConfigMap reference, no
  Ingress, and the `--allowed-hosts` value equal to the host and port in the
  LiteLLM URL.
- The [shared-namespace checklist](../agents/shared-namespaces.md), the
  [`adding-an-app`](../../.agents/skills/adding-an-app/SKILL.md) skill, a
  `TODO.md` row, and a rollout plan in `docs/rollouts/`.

## Consequences

- **Any pod in the cluster can run code in the browser pod.** The LiteLLM key
  and `disallowed_tools` apply only on the LiteLLM path. A pod that calls the
  Service directly needs no key and gets all 25 tools, including
  `browser_run_code_unsafe` (F6). Because `--isolated` shares one Chromium
  and one Node process (F5), that code can also read and change the live
  contexts of other sessions: cookies, logins, page content and tool
  results. Decision 4 limits the process to an unprivileged pod with no
  ServiceAccount token, no Secret and no persistent data, but with network
  access. A login stored in one session is inside that shared process.
- **The browser is a way into internal HTTP services (SSRF).** Anyone with a
  LiteLLM key, or any pod, can open whatever the pod can reach: ClusterIP
  services that rely on being internal, node addresses, and the home LAN if it
  is routed from the nodes. On k3d this includes Mailpit, which shows Pocket ID
  login codes (ADR-023). `--blocked-origins` does not close this (F6); egress
  policy needs a CNI that enforces it (ADR-019).
- **Prompt injection reaches further.** A web page is untrusted input. An agent
  that reads one through this gateway may also hold the gateway's other tools,
  such as Tailscale `device_action`. Per-key MCP lists already exist (F7).
  v1 keeps `allow_all_keys: true`, matching the other four servers, and does
  not set `mcp_allow_all_keys_respects_mcp_scope`, so a narrower key still
  sees the browser tools. Narrowing that is a later LiteLLM change, not part
  of this ADR.
- **Every key sees 24 more tools.** They take space in the context of each
  agent that lists the gateway's tools.
- **Clients must keep their MCP session.** A client that does not send
  `Mcp-Session-Id`, and a call through `/mcp-rest/tools/call`, start from a
  blank page on every call (F7). One-shot navigation still works; multi-step
  browsing does not. A gateway session idle for 30 minutes can be cleaned up
  (F7), which drops the page before Playwright's one-hour context close.
- **A browser restart breaks open sessions.** After a deploy, an eviction or an
  out-of-memory kill, agents must reconnect to LiteLLM (F8, #56014). Logins and
  open pages are lost, because profiles are in memory. Adding or removing the
  LiteLLM entry also restarts the gateway (`checksum/config`, decision 6).
- **A missing browser can stall `tools/list`.** The fifth upstream is prepared
  in turn on v1.113.0 (F8). A listing fails outright only when every server
  fails. T4 and T13 measure whether the other four servers still answer inside
  the client timeout. The concurrent-start fix is in `v1.117.0-rc.1`, not in
  stable `v1.116.0`. If a gate fails, the choices are to wait for a stable
  release that contains `_start_relays`, to pin that rc, or to leave the
  LiteLLM entry off. That choice returns to the owner. A LiteLLM upgrade is a
  separate change.
- **RAM.** Chromium grows with each open page and with each session context,
  and all sessions share one process and one limit (F5). LiteLLM allows 100
  stateful sessions per owner and v1 sets no lower cap (F7). An idle
  Playwright context closes after one hour, and the shared-browser client
  count drops only when that backend is disposed (F5). A heavy page or
  enough leftover contexts can end every session. On an 8 GiB prod worker
  this competes with the other apps, so prod needs the T8 number before the
  owner enables it.
- **No Chromium sandbox.** The image passes `--no-sandbox`, so the container is
  the only barrier around a compromised page. This makes prompt image bumps
  matter, and they are manual.
- **The image is large** (about 1.6 GB), so the first start on a node is slow.
- **No new certificate, DNS name, database, Secret or backup.**

## Test plan

Prove on the reused k3d sandbox with
[`testing-app-changes`](../../.agents/skills/testing-app-changes/SKILL.md). The
local proof above does not replace these steps: it did not use Kubernetes, the
`litellm-helm` chart, or the other four upstreams.

- **T1. Render.** `helm template` gives the three objects of decision 7, the
  Deployment `serviceAccountName` is `app-playwright-mcp`, and there is no
  Secret or ConfigMap reference. `check-features-overlays.sh`,
  `check-litellm.sh` and `check-playwright-mcp.sh` pass.
- **T2. Health.** `app-playwright-mcp` is `Synced`/`Healthy`. The pod is `Ready`
  on the TCP probes with zero restarts after 10 minutes. `/dev/shm` is not a
  pod volume (Amendment 2026-12-30).
- **T3. Host check.** From a pod in `platform-apps`, `initialize` on the real
  Service DNS name returns `200`; the short name `app-playwright-mcp:8931`
  returns `403`.
- **T4. Gateway list.** With a LiteLLM key, `tools/list` on `/mcp` shows the
  `playwright_mcp-browser_*` tools without `browser_run_code_unsafe`, and the
  four existing upstreams still list theirs. Without a key the answer is `401`.
  Record the `tools/list` time after `notifications/initialized`, with and
  without the new entry. **Gate:** if the new entry makes a client time out,
  stop and return to the owner with the three choices in Consequences: a
  stable LiteLLM release that contains `_start_relays`, `v1.117.0-rc.1`, or
  leaving the entry off. `v1.116.0` is not that stable fix.
- **T5. Browse.** Through LiteLLM `/mcp` with a key: one navigate and one
  snapshot in the same session return the page content. Record the `Host`
  header LiteLLM sends to the Service. Repeat with one real agent client and
  record whether it keeps its session. After more than 60 minutes idle on one
  session, record the next snapshot's error, whether a new gateway session
  still browses, and whether the pod restarted.
- **T6. Restart.** Delete the pod during a session. Record the error the client
  sees, and that a new gateway session works.
- **T7. Slow page.** A page that never answers returns a Playwright timeout
  error at about 45 s, and the next navigation works.
- **T8. Memory.** Record the working set idle, with one heavy page, with three
  sessions open, and with several sessions abandoned without `DELETE`. After
  the LiteLLM idle cleanup window, record whether memory falls. Set requests
  and the limit from these numbers; there is no `/dev/shm` size to set
  (Amendment 2026-12-30).
- **T9. Exposure.** No Ingress and no Tailscale device exist for the app, and
  the Service type is `ClusterIP`. From a pod, with no LiteLLM key, call the
  Service `/mcp` and record that all 25 tools are listed, including
  `browser_run_code_unsafe`. The merged prod profile does not contain
  `app-playwright-mcp`, and a prod render of LiteLLM has no `playwright_mcp`.
- **T10. NetworkPolicy.** `terraform plan` with the default flag shows no
  change; with `network_policies_enabled = true` it shows the allow rule of
  decision 8. Enforcement is not tested, because the sandbox does not verify
  deny (ADR-019).
- **T11. Rollback.** Decision 11 leaves no Deployment, Service or
  ServiceAccount, and LiteLLM still serves the other four upstreams.
- **T12. Reachability.** Through LiteLLM, open Mailpit, the Kubernetes API,
  a node address and one LAN address, and record which ones the browser can
  load. This does not close SSRF; it records the accepted blast radius.
- **T13. Browser down.** Pause the Argo CD application controller so
  `selfHeal` does not restore the pod (Amendment 2026-12-30), scale
  `app-playwright-mcp` to zero, and record `tools/list` time plus one tool
  call on each of the other four upstreams. Restore the replica and the
  controller afterwards. **Gate:** if those calls miss
  the client timeout, stop and return to the owner with the same three
  choices as T4. Separately, start or restart LiteLLM while the browser
  Service has no ready endpoint, and record whether the gateway becomes
  ready and whether the browser tools appear after the pod is Ready without
  another LiteLLM restart.

## Amendment (2026-12-30): what the prototype found

A prototype ran this ADR on `homelab-sandbox-103`, and the pinned
`playwright-core` source and image were read again. The product, the trust
model and the status of this ADR do not change. The
[implementation design](../superpowers/specs/2026-12-30-adr-058-playwright-mcp-design.md)
has the evidence for each point (its R1–R7 rows).
The owner accepted A2, A3 and A6, which change the text above, on 2026-12-30.

- **A1. A page is read with `browser_snapshot` (Consequences).**
  `browser_navigate` and other actions return a link to a snapshot file in the
  pod, not the page, and `file://` is blocked, so an agent cannot open it.
  Agents call `browser_snapshot` to see a page. No flag changes this in
  v0.0.88. A follow-up action still returns a short inline diff.
  `--snapshot-mode=none` would write no files and also drop that diff; it is
  not used.
- **A2. Output eviction is on (decision 4).**
  `--output-max-size=10485760` is added. Without it nothing is evicted. The
  budget is per session, a session's directory stays after the session ends,
  and a file saved with an explicit `filename` is never evicted. The volume's
  `sizeLimit` bounds the pod: past 1 GiB the kubelet evicts it, with the
  consequences of a restart.
- **A3. No `/dev/shm` volume (decisions 4 and 7, T2, T8).** Playwright always
  starts Chromium with `--disable-dev-shm-usage`, so its shared memory goes to
  `/tmp`. The pod has two `emptyDir` volumes, not three. The runtime's own
  64 MiB `/dev/shm` remains. T2 checks that `/dev/shm` is not a pod volume, and
  T8 sets no `/dev/shm` size.
- **A4. Resources (decision 4).** Requests `100m`/`256Mi`, limits `2`/`2Gi`.
  Prototype working set: 64 MiB idle, 217 and 308 MiB with one and three
  simple sessions, 745 MiB with one heavy page, 412 MiB with five abandoned
  sessions. Two heavy pages project to about 1426 MiB, 93% of the prototype's
  1536 MiB limit. T8 repeated the measurement on this configuration (peak
  working set): 76 MiB idle, 233 and 343 MiB with one and three simple
  sessions, 620 MiB with one heavy page (`theverge.com`), 1099 MiB with two
  heavy pages in two sessions. The limit stays `2Gi`.
- **A5. After the idle close the page is lost silently (F5, T5).** With
  `--idle-timeout=15000`, the next `browser_snapshot` in the same MCP session
  returned `about:blank` with no error, and navigation then worked. No new MCP
  session is needed. T5 records what a client sees through LiteLLM.
- **A6. T13 pauses the application controller (T13).** Pausing auto-sync on the
  app does not stick, because the ApplicationSet writes the sync policy back
  within a minute ([Argo CD notes](../agents/argocd.md)).
- **A7. Each new gateway session loads the other upstreams (F8, T4, T13).** The
  `tools/list` time stayed low (median 0.81 s with the entry, 0.47 s without),
  but the entry has a second cost. On `initialize`, LiteLLM v1.113.0 opens a
  notification relay to each upstream that advertises `listChanged`, and every
  relay lists the catalog of **all** upstreams twice (`subscriptions.py`,
  `_listing`). Playwright advertises it. On the sandbox one new session then
  cost the `tailscale-mcp` sidecar about 12 requests, against almost none without
  the entry, and that sidecar answers `429` after 120 requests in a minute.
  About 5 to 9 new sessions in one minute reach the limit. For up to a minute
  `tailscale_mcp` then fails and `tools/list` takes 4 to 25 s. Tool calls in an
  open session add almost nothing.
  - The figure without the entry comes from a sandbox where `openrouter_mcp`
    answers `401`, which ends the relay setup early. `argocd_mcp` and
    `tailscale_mcp` advertise `listChanged` too, so a cluster where every
    upstream works may already pay this cost. That was not measured.
  - By its source, `v1.117.0-rc.1` lists only the relay's own upstream. Stable
    `v1.116.0` does not. The rc was not run.
  - **Owner decision, 2026-12-30:** accept this on k3d with LiteLLM v1.113.0.
    Prod stays off until a stable LiteLLM release contains that change.
