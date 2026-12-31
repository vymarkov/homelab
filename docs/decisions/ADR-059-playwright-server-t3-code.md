# ADR-059: Playwright browser server on the tailnet for T3 Code agents

- Status: Proposed
- Date: 2026-12-31
- Deciders: owner
- Related:
  - [ADR-058](ADR-058-playwright-mcp.md) (Playwright MCP behind LiteLLM; same image, same findings F2–F6; unchanged by this ADR)
  - [ADR-052](ADR-052-eso-sops-provider.md) (the bearer token's Secret path: ExternalSecret + eso-sops-provider)
  - [ADR-015](ADR-015-stakater-reloader.md) (Reloader for the token Secret and the Caddy ConfigMap)
  - [ADR-019](ADR-019-shared-platform-namespaces.md) (`platform-apps`, NetworkPolicy off)
  - [ADR-026](ADR-026-verdaccio-npm-registry.md) (per-profile overlays; prod-only enablement)
  - [ADR-034](ADR-034-public-homelab-repo.md) (no tailnet name, host or token in this public repo)
  - [ADR-038](ADR-038-t3-relay-k3d.md) (T3 Code in this lab; Tailscale Ingress pattern)

## Context

T3 Code agents (Claude Code, Codex) run on the owner's workstation and get
MCP servers from T3 Code's environment config (stdio commands that read their
tokens from `~/.config/t3-mcp/`). None of them has a browser in the cluster.
ADR-058 runs Playwright MCP in `platform-apps`, but only as a ClusterIP
upstream of LiteLLM, and it is off in prod. Its prototype also found that
snapshot files stay in the pod, out of the agent's reach (ADR-058 A1), and
that LiteLLM loses sessions after an upstream restart (ADR-058 F8).

Owner intake (2026-12-31):

1. **Topology:** the browser runs in the cluster as a Playwright server
   (`run-server`, WebSocket). Playwright MCP runs locally in T3 Code over stdio
   and connects to that server. No MCP server is published on the tailnet.
2. **Access:** a bearer-token proxy in front of the Playwright server. Its
   token is a cluster Secret and a local file for T3 Code.
3. **Enablement:** prod only. k3d stays off, except for the temporary sandbox
   proof.
4. **ADR-058:** stays as it is. Its pod keeps its own Chromium.

### Findings (checked 2026-12-31)

- **F1. Edition and licenses.** Playwright and Playwright MCP are Apache-2.0
  (ADR-058 F1). Caddy is Apache-2.0
  ([repo](https://github.com/caddyserver/caddy)). No paid tier is involved.
- **F2. Client and server versions must match.** The Playwright server
  rejects a client whose `major.minor` differs (`userAgentVersionMatchesErrorMessage`
  in `playwright-core` `1.67.0-alpha-2026-12-17`, `lib/coreBundle.js`).
  `@playwright/mcp@0.0.88` pins `playwright-core` `1.67.0-alpha-2026-12-17`;
  the newest stable Playwright is `1.66.1`
  (npm, 2026-12-17), and `mcr.microsoft.com/playwright` has no `v1.67` tag.
  So a server from the stable `mcr.microsoft.com/playwright:v1.66.1-noble`
  image would reject the current MCP.
- **F3. The MCP image contains the server.** `mcr.microsoft.com/playwright/mcp:v0.0.88`
  (digest in ADR-058 F2) ships `/app/node_modules/playwright-core` and
  Chromium. Its hidden `run-server` command takes `--port`, `--host`,
  `--allowed-hosts` (replaces the default list), `--path` (default `/`),
  `--max-clients`, `--mode` and `--unsafe`, and has no authentication
  (`program4.command("run-server")` and `runServer` in the same file). Running
  the server from this image with `npx -y @playwright/mcp@0.0.88` on the client
  gives the same `playwright-core` build on both sides.
- **F4. One Chromium per connection.** In default mode every WebSocket
  connection launches its own browser (`_initLaunchBrowserMode`) and closes it
  when the connection ends. Without `--unsafe`, a client cannot set `args`,
  `executablePath` or `ignoreAllDefaultArgs` (`filterLaunchOptions`).
  `chromiumSandbox` defaults to off, so Chromium gets `--no-sandbox`.
  `--max-clients` is a semaphore: a connection over the limit waits; it is not
  refused.
- **F5. The client must name the browser.** The server takes the browser from
  the `x-playwright-browser` header or the `browser` query parameter. Playwright
  MCP's `connectToBrowser` sends no browser name, and a missing name leaves
  `this._playwright[null]` undefined. The endpoint therefore carries
  `?browser=chromium`.
- **F6. Remote mode in Playwright MCP v0.0.88.** `--endpoint <url>` sets
  `browser.remoteEndpoint`. `PLAYWRIGHT_MCP_REMOTE_HEADERS` (format
  `Name: value`) adds headers to the WebSocket upgrade (`remoteConnectOptions`,
  `headerParser`). With a remote endpoint the profile is not isolated, and the
  MCP creates one context if the browser has none (`createRemoteBrowser`).
  Ownership is `"attached"`, so the default one-hour idle close does not run;
  an explicit `--idle-timeout` does (`createIdleTimer`). Snapshots, screenshots
  and other output files are written by the local MCP process, on the
  workstation.
- **F7. Caddy as the proxy.** `caddy:2.11.9-alpine`, index digest
  `sha256:003a97808e781aa9f7e75cc2f43d34d461099031faf5e20faefb9f61126836f0`
  (Docker Hub, released 2026-11-13, `linux/amd64` and `linux/arm64`).
  `reverse_proxy` proxies WebSocket upgrades. The `header` matcher matches an
  exact value. `{$VAR}` is substituted when the Caddyfile is parsed.
  `header_up Host {upstream_hostport}` rewrites the upstream `Host`. Global
  `admin off`, `auto_https off` and `persist_config off` exist
  ([options](https://caddyserver.com/docs/caddyfile/options),
  [reverse_proxy](https://caddyserver.com/docs/caddyfile/directives/reverse_proxy),
  [matchers](https://caddyserver.com/docs/caddyfile/matchers)). No other
  in-repo app uses Caddy. The only proxy sidecar here is oauth2-proxy
  (OneTimeSecret), which checks OIDC sessions, not a static bearer.
- **F8. Secret path.** `platform-apps` already has the `eso-sops` SecretStore
  (`argocd/bootstrap/eso-sops/secretstores.yaml`). LiteLLM is the pattern to
  copy: a `secretsPath` with a `*.yaml.example` template and an
  `esoSecretsPath` with an `ExternalSecret` (`extract.key:
  platform-apps/<name>`). Reloader watches `platform-apps`.
- **F9. Tailscale Ingress.** Apps in this repo publish through
  `className: tailscale` with `tls.hosts: "<name>{{ .Values.global.tsSuffix }}"`
  (Atuin, T3 relay). The proxy pod runs in `tailscale-system`, and
  `terraform/network-policies.tf` has one allow rule per such app. This repo
  does not manage the Tailscale ACL (`tailscale_acl` `count = 0`, ADR-021).
- **F10. Prod cluster.** Workers have 2 vCPU and 8 GiB, and PodSecurity
  `baseline` is enforced (ADR-057 F9). Chromium measured 233 MiB for one simple
  session and 620 MiB for one heavy page (ADR-058 A4).
- **Unknown, settled by the Test plan:** whether the Tailscale Ingress proxy
  carries the WebSocket upgrade (T3); whether a server-side launch with no
  launch options is headless (T4); what an explicit `--idle-timeout` does to
  an attached remote browser (T6).

## Options

### Topology (owner chose A)
- **A. Browser server in the cluster, MCP local in T3 Code (chosen).** Output
  files stay with the agent, and LiteLLM sessions are not involved. Cost: a
  WebSocket endpoint on the tailnet, and the local MCP version is tied to the
  server image (F2).
- B. Browser server plus an MCP Deployment, with the MCP on the tailnet.
  It publishes `browser_run_code_unsafe` (RCE in the pod, ADR-058 F6), and the
  snapshot files stay in the pod. **Rejected.**
- C. T3 Code calls LiteLLM `/mcp` (ADR-058 as is). Nothing to deploy, but it
  keeps the session bugs and the unreadable files, and it is off in prod until
  a stable LiteLLM fix. **Rejected.**

### Server image
- **A. `run-server` from the Playwright MCP image (chosen).** The versions on
  both sides match by construction (F3). Cost: `run-server` is a hidden
  command, and the image is about 1.6 GB.
- B. `mcr.microsoft.com/playwright:v1.66.1-noble`. It is the documented server
  image, but it fails against MCP v0.0.88 (F2), and its docs start the server
  with `npx -y playwright@…`, which downloads at every start. **Rejected.**
- C. Our own image. It adds a build workflow and gains nothing over A.
  **Rejected.**

### Access (owner chose C)
- A. Tailnet only, no token. **Rejected** by the owner.
- B. A secret `--path`. It puts the token in the URL. **Rejected.**
- **C. Bearer-token proxy sidecar (chosen).** Cost: a second container, a
  ConfigMap and a Secret.

### Proxy
- **A. Caddy (chosen).** WebSocket support needs no configuration, and the
  config is a few lines (F7).
- B. nginx (`nginx-unprivileged`). It works too, but it needs an explicit
  `Upgrade`/`Connection` block and an `envsubst` template for the token.
  **Rejected.**
- C. oauth2-proxy. It checks OIDC sessions, not a static bearer, and
  Playwright clients cannot do a browser login. **Rejected.**

## Decision

1. **Topology and trust (owner).** Run a Playwright server in the cluster
   that only a bearer-token proxy can reach. Publish that proxy on the tailnet
   through a Tailscale Ingress. T3 Code runs Playwright MCP locally over stdio,
   with `--endpoint` pointing at the proxy. No MCP server is published.
2. **Argo row `app-playwright-server`** in `argocd/config/features.yaml`:
   chart `app-template` **4.6.2**, `valuesPath: argocd/apps/playwright-server`,
   `secretsPath: argocd/apps/playwright-server/secrets`, `esoSecretsPath:
   argocd/apps/playwright-server/externalsecrets`, `namespace: platform-apps`,
   `createNamespace: "false"`, `autoSync: "true"`, wave `10`,
   `enabled: "false"`. It has no `pocketIdClient`, `waitForCrds` or `homepage`
   key.
3. **Namespace `platform-apps`,** next to ADR-058. No other app depends on this
   service, so it does not belong in `platform-system` (ADR-019). The SecretStore
   and the Reloader watch already exist there (F8). Who else can read the
   token: any principal that can read Secrets in `platform-apps`, which today
   is Argo CD, ESO and the Reloader Role. No other workload mounts it.
4. **Pod: one controller `main`,** `forceRename: app-playwright-server`,
   `replicas: 1`, `strategy: Recreate`. It has its own ServiceAccount
   (`serviceAccount.app-playwright-server: {}`, as in ADR-058),
   `automountServiceAccountToken: false` and `enableServiceLinks: false`. It
   runs as uid/gid 1000 with `seccompProfile: RuntimeDefault`. Both containers
   use `readOnlyRootFilesystem: true`, `allowPrivilegeEscalation: false` and
   drop all capabilities.
   - **Container `browser`:** image `mcr.microsoft.com/playwright/mcp:v0.0.88`
     with the ADR-058 digest. The entrypoint is replaced:

     ```yaml
     command: ["/usr/bin/tini", "-s", "--", "node",
               "/app/node_modules/playwright-core/cli.js", "run-server"]
     args: ["--host=127.0.0.1", "--port=3000", "--max-clients=3"]
     ```

     It listens on loopback, so only Caddy in the same pod can reach it. With
     no `--allowed-hosts`, the default loopback list applies; Caddy rewrites
     `Host` to `127.0.0.1:3000`. No `--unsafe` (F4).
     `--max-clients=3` bounds memory: three heavy pages are about 1.8 GiB (F10).
     Volumes: `emptyDir` at `/home/node` and `/tmp`, 1 GiB `sizeLimit` each, no
     `/dev/shm` volume (ADR-058 A3). Probes: `exec`
     `node -e` connecting to `127.0.0.1:3000`, because a kubelet TCP probe
     uses the pod IP and the server listens on loopback. Requests `100m`/`256Mi`,
     limits `2`/`2Gi`, checked by T7.
   - **Container `proxy`:** image `caddy:2.11.9-alpine` with the F7 digest,
     `caddy run --config /etc/caddy/Caddyfile --adapter caddyfile`.
     `PLAYWRIGHT_SERVER_TOKEN` comes from `secretKeyRef` (Secret
     `playwright-server`, key `PLAYWRIGHT_SERVER_TOKEN`). `XDG_CONFIG_HOME` and
     `XDG_DATA_HOME` point at `emptyDir` volumes. Requests `10m`/`32Mi`, limits
     `500m`/`128Mi`. Probes: `httpGet /healthz` on `8080`. The Caddyfile is an
     app-template ConfigMap:

     ```caddy
     {
       admin off
       auto_https off
       persist_config off
     }
     :8080 {
       @health path /healthz
       respond @health 200
       @authorized header Authorization "Bearer {$PLAYWRIGHT_SERVER_TOKEN}"
       handle @authorized {
         reverse_proxy 127.0.0.1:3000 {
           header_up Host {upstream_hostport}
           header_up -Authorization
         }
       }
       respond 401
     }
     ```

5. **Network path.** T3 Code → `wss://playwright-server.<tailnet>.ts.net/?browser=chromium`
   (TLS ends at the Tailscale proxy pod) → Service `app-playwright-server`
   ClusterIP port `8080`, plain HTTP → Caddy (bearer check) → `127.0.0.1:3000`.
   The Ingress follows the T3 relay shape: `className: tailscale`,
   `tls.hosts: "playwright-server{{ .Values.global.tsSuffix }}"`.
   A pod in the cluster also needs the token: the Service port is Caddy, not
   the server. This closes the in-cluster gap that ADR-058 accepted.
6. **Secret (ADR-052 path).** `argocd/apps/playwright-server/secrets/sopssecret-playwright-server.yaml.example`
   is the template (`PLAYWRIGHT_SERVER_TOKEN: '{{ template "hexsecret" "playwright-server" }}'`).
   `externalsecrets/externalsecret-playwright-server.yaml` extracts
   `platform-apps/playwright-server` from `eso-sops`. The owner puts the
   encrypted file into the private secrets repo before prod enablement. The
   k3d proof uses a dummy `examples/complete/secrets/sopssecret-playwright-server.enc.yaml`.
   No secret appears in values, ConfigMaps or Terraform. This is a new Secret,
   not a new secret path, so `secret-exceptions.md` does not change.
7. **Reloader (ADR-015).** On `controllers.main.annotations`:
   `secret.reloader.stakater.com/reload: "playwright-server"` and
   `configmap.reloader.stakater.com/reload: "<rendered Caddyfile ConfigMap name>"`.
   T1 takes the ConfigMap name from `helm template` and asserts that the pod
   reads no other Secret or ConfigMap. A rotation restarts the pod and drops
   open browser sessions.
8. **Enablement: prod only (owner).** `features.prod.yaml` sets
   `app-playwright-server` to `enabled: "true"`. `features.k3d.yaml` does not
   list it. The sandbox proof enables it on a temporary branch overlay
   ([`testing-app-changes`](../../.agents/skills/testing-app-changes/SKILL.md)),
   which is never merged. Order on prod: the secret is in the secrets repo, the
   ExternalSecret is `Ready`, then the row is synced.
9. **T3 Code config (outside this repo).** The owner adds one entry to the T3
   Code environment (T3 Code's MCP server settings, not a file in this repo)
   and keeps the token in `~/.config/t3-mcp/playwright-server-token` (mode
   `0600`), as the other entries do:

   ```json
   "playwright": {
     "command": "sh",
     "args": ["-c", "PLAYWRIGHT_MCP_REMOTE_HEADERS=\"Authorization: Bearer $(cat \"$HOME/.config/t3-mcp/playwright-server-token\")\" exec npx -y @playwright/mcp@0.0.88 --endpoint 'wss://playwright-server.<tailnet>.ts.net/?browser=chromium' --idle-timeout=600000"]
   }
   ```

   `--idle-timeout=600000` frees a pod browser after 10 idle minutes (F6,
   settled by T6). The MCP version is bumped with the image tag, always both
   (F2). A runbook `docs/runbooks/playwright-server-t3-code.md` records this
   entry with placeholders, since the public repo names no tailnet (ADR-034).
10. **Terraform.** No `*_enabled` flag and no `examples/` variable: Terraform
    owns no object the app needs. One allow rule
    `playwright_server_allow_ingress` in `terraform/network-policies.tf`, gated
    on `network_policies_enabled`. It admits TCP `8080` to pods labelled
    `app.kubernetes.io/instance: app-playwright-server` from namespace
    `tailscale-system`. It is the second entry in the file comment's exception
    list, after ADR-058.
11. **OIDC / Pocket ID: evaluated, not used.** No person logs in, and a
    Playwright client cannot follow an OIDC redirect. The bearer token is the
    gate. No group, client, Homepage tile or `*-oidc` Secret.
12. **Rollback.** There is no data and nothing to migrate. (1) Remove the T3
    Code entry. (2) Disable the row in `features.prod.yaml` and wait until the
    Application is gone. (3) Delete the Deployment, Service, Ingress,
    ConfigMap, ServiceAccount and ExternalSecret by hand
    (`preserveResourcesOnDeletion`, as ADR-058 decision 11). (4) Remove the
    stale Tailscale device in the admin console.

### Implementation touchpoints

- `scripts/check-features-overlays.sh`: add `app-playwright-server` to the prod
  allow list only.
- `scripts/check-playwright-server.sh`, wired into `helm-charts.yaml`, in the
  style of `check-playwright-mcp.sh`: object names, both digests, `--host=127.0.0.1`,
  no `--unsafe`, the Service port is the Caddy port, the Reloader annotation
  matches the rendered Secret and ConfigMap names, and the Ingress host.
- The [shared-namespace checklist](../agents/shared-namespaces.md), the
  [`adding-an-app`](../../.agents/skills/adding-an-app/SKILL.md) touchpoints, a
  `TODO.md` row, the runbook of decision 9, and a rollout plan in
  `docs/rollouts/`.

## Consequences

- **The browser is a way into prod networks (SSRF).** Anyone with the token
  can make Chromium open ClusterIP services, node addresses and the LAN if it
  is routed from the nodes. The token is on the owner's workstation, and the
  agents that use it read untrusted pages. T10 records what is reachable.
- **Code that a page or agent runs stays in Chromium.** The server gets no
  `--unsafe`, so a client cannot change the browser binary or its flags (F4).
  Chromium runs without its own sandbox (F4), so the container is the only
  barrier.
- **`browser_run_code_unsafe` now runs on the workstation.** The local MCP
  exposes all its tools, as `.cursor/mcp.json` already does. Playwright MCP
  has no flag that hides one tool. This ADR does not change that risk.
- **The token is all-or-nothing.** There is one token, no per-agent identity,
  and no audit beyond Caddy's access log. A leaked token gives full browser
  access from anywhere on the tailnet. Rotation restarts the pod (decision 7).
  Caddy compares the header as a plain string, not in constant time.
- **Version lock.** The local MCP must match the server image's
  `playwright-core` `major.minor` (F2). Bumping one without the other gives
  every agent a version-mismatch error.
- **Capacity is three browsers.** Each T3 Code thread with the MCP open holds
  one Chromium until it is idle for 10 minutes or exits. A fourth waits (F4),
  and the client times out. A pod restart ends every open session; the next
  tool call reconnects, but cookies and open pages are lost.
- **Two Chromium deployments.** ADR-058 keeps its own pod. Moving it onto this
  server is a later, separate decision.
- **Prod first.** Nothing runs on k3d by default, so the only k3d evidence is
  the temporary sandbox proof.
- **New on prod:** one Tailscale device and certificate
  (`playwright-server`), one Secret, one ConfigMap. No database and no backup.

## Test plan

Prove on the reused k3d sandbox with
[`testing-app-changes`](../../.agents/skills/testing-app-changes/SKILL.md),
with the row on through a temporary branch overlay (decision 8), then on prod
after the owner's go.

- **T1. Render.** `helm template` gives the ServiceAccount, Service, Deployment,
  ConfigMap and Ingress, and the ExternalSecret path renders. Record the
  ConfigMap name used in decision 7. The pod reads only `playwright-server` and
  that ConfigMap. `check-features-overlays.sh` and `check-playwright-server.sh`
  pass.
- **T2. Health.** The Application is `Synced`/`Healthy`, the ExternalSecret is
  `Ready`, and both containers are `Ready` with zero restarts after 10 minutes.
- **T3. Auth and WebSocket over the tailnet.** From the workstation: no header
  → `401`; wrong token → `401`; right token → WebSocket `101`. A
  `playwright-core` `1.67.0-alpha-2026-12-17` script `connect`s, opens a page
  and reads its title. **Gate:** if the Tailscale proxy does not carry the
  upgrade, stop and return to the owner.
- **T4. T3 Code end to end.** With the decision 9 entry, one agent runs
  `browser_navigate` and then `browser_snapshot`. The snapshot file is on the
  workstation, and the pod log shows a launch. Record whether the launched
  Chromium is headless. **Gate:** if not, add `launch-options` with
  `{"headless":true}` to the endpoint query and repeat.
- **T5. Version mismatch.** A `1.66.1` client gets the mismatch error, not a
  hang. This proves the error agents see after a one-sided bump.
- **T6. Idle and capacity.** With `--idle-timeout=600000`, record that the pod
  Chromium closes after 10 idle minutes and that the next call reconnects.
  Open four clients and record what the fourth sees.
- **T7. Memory.** Working set idle, with one heavy page, and with three
  sessions. Set requests and limits from these numbers.
- **T8. In-cluster.** From another pod in `platform-apps`, the Service without
  the token gets `401`. Port `3000` on the pod IP is refused.
- **T9. Rotation.** Change the token; Reloader restarts the pod; the old token
  gets `401` and the new one works.
- **T10. Reachability (prod).** Through the server, open the Kubernetes API, a
  node address, one LAN address and one ClusterIP service. Record which load.
  This does not close SSRF; it records the accepted blast radius.
- **T11. NetworkPolicy.** `terraform plan` with the default flag shows no change;
  with `network_policies_enabled = true` it shows the decision 10 rule.
- **T12. Rollback.** Decision 12 leaves no object and no Tailscale device.
