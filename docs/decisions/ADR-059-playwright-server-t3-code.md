# ADR-059: Playwright browser server on the tailnet for T3 Code agents

- Status: Proposed
- Date: 2026-12-31
- Deciders: owner
- Related:
  - [ADR-058](ADR-058-playwright-mcp.md) (Playwright MCP behind LiteLLM; same image, same findings F2–F6; unchanged by this ADR)
  - [ADR-052](ADR-052-eso-sops-provider.md) (the bearer token's Secret path: ExternalSecret + eso-sops-provider)
  - [ADR-015](ADR-015-stakater-reloader.md) (Reloader for the token Secret and the Caddy ConfigMap)
  - [ADR-019](ADR-019-shared-platform-namespaces.md) (`platform-apps`; decision 4: the CNI ADR that prod enablement waits for)
  - [ADR-038](ADR-038-t3-relay-k3d.md) (per-cluster opt-in through `argocd_app_enable_overrides`; Tailscale Ingress pattern)
  - [ADR-034](ADR-034-public-homelab-repo.md) (no tailnet name, host or token in this public repo)

## Context

T3 Code agents (Claude Code, Codex) run on the owner's workstation and get
MCP servers from T3 Code's environment config (stdio commands that read their
tokens from `~/.config/t3-mcp/`). None of them has a browser, and none has a
Playwright MCP today. ADR-058 runs Playwright MCP in `platform-apps`, but only
as a ClusterIP upstream of LiteLLM, and it is off in prod. Its prototype also
found that snapshot files stay in the pod, out of the agent's reach (ADR-058
A1), and that LiteLLM loses sessions after an upstream restart (ADR-058 F8).

Owner intake (2026-12-31):

1. **Topology:** the browser runs in the cluster as a Playwright server
   (`run-server`, WebSocket). Playwright MCP runs locally in T3 Code over stdio
   and connects to that server. No MCP server is published on the tailnet.
2. **Access:** a bearer-token proxy in front of the Playwright server. Its
   token is a cluster Secret and a local file for T3 Code.
3. **Enablement:** prod only. k3d stays off, except for the temporary sandbox
   proof.
4. **ADR-058:** stays as it is. Its pod keeps its own Chromium.
5. **Egress (2026-12-31):** Playwright as is, with unrestricted egress, is
   not acceptable on prod (F14). The pod requires an egress NetworkPolicy that
   allows the internet only, and prod enablement waits until the cluster
   enforces it.

### Findings (checked 2026-12-31)

"Code" below is `lib/coreBundle.js` of `playwright-core`
`1.67.0-alpha-2026-12-17`. Docker results come from the review on
2026-12-31: both images by digest, uid 1000, read-only root filesystem, all
capabilities dropped, no Kubernetes and no Tailscale.

- **F1. Edition and licenses.** Playwright and Playwright MCP are Apache-2.0
  (ADR-058 F1). Caddy is Apache-2.0
  ([repo](https://github.com/caddyserver/caddy)). No paid tier is involved.
- **F2. Client and server versions must match.** The Playwright server
  rejects a client whose `major.minor` differs
  (`userAgentVersionMatchesErrorMessage`); in Docker a `1.66.1` client got
  `428` with a version message. `@playwright/mcp@0.0.88` pins `playwright-core`
  `1.67.0-alpha-2026-12-17`. The newest stable Playwright is `1.66.1` (npm,
  2026-12-17), and `mcr.microsoft.com/playwright` has no `v1.67` tag. So a
  server from the stable `mcr.microsoft.com/playwright:v1.66.1-noble` image
  would reject the current MCP.
- **F3. The MCP image contains the server.** `mcr.microsoft.com/playwright/mcp:v0.0.88`
  (digest in ADR-058 F2) ships `/app/node_modules/playwright-core` and
  Chromium. Its hidden `run-server` command takes `--port`, `--host`,
  `--allowed-hosts` (replaces the default list), `--path` (default `/`),
  `--max-clients`, `--mode` and `--unsafe`, and has no authentication
  (`program4.command("run-server")`, `runServer`). Running the server from this
  image and `npx -y @playwright/mcp@0.0.88` on the client gives the same
  `playwright-core` build on both sides.
- **F4. One Chromium per connection.** In default mode every WebSocket
  connection launches its own browser (`_initLaunchBrowserMode`) and closes it
  when the connection ends. Without `--unsafe`, a client cannot set `args`,
  `executablePath` or `ignoreAllDefaultArgs` (`filterLaunchOptions`); it can
  set `channel`. `chromiumSandbox` defaults to off, so Chromium gets
  `--no-sandbox`. `--max-clients` is a semaphore: a connection over the limit
  waits; it is not refused.
- **F5. Launch parameters the client must send.** The server takes the browser
  name from the `x-playwright-browser` header or the `browser` query parameter.
  Playwright MCP sends none, and a missing name leaves `this._playwright[null]`
  undefined. A server-side launch is headless by default
  (`_validateLaunchOptions`), and a headless launch without `channel` picks
  `chromium-headless-shell` (`getExecutableName`). The image installs Chromium
  with `install --no-shell chromium`
  ([Dockerfile](https://github.com/microsoft/playwright-mcp/blob/v0.0.88/Dockerfile)),
  so that launch fails with `Executable doesn't exist at
  /ms-playwright/chromium_headless_shell-…` (Docker). The endpoint therefore
  carries `browser=chromium` and `launch-options={"channel":"chromium"}`; with
  both, navigate and snapshot worked through Caddy with the token (Docker).
- **F6. Remote mode in Playwright MCP v0.0.88.** `browser.remoteEndpoint` is
  a string (`--endpoint`) or an object with `endpoint`, `headers` and
  `timeout`, read from a `--config` file. `PLAYWRIGHT_MCP_REMOTE_HEADERS`
  (format `Name: value`) adds headers to the WebSocket upgrade and is merged
  with the object's headers (`remoteConnectOptions`, `headerParser`); the MCP
  reads it once, at start. A string endpoint sets no connect deadline: in
  Docker a fourth client over `--max-clients=3` waited 25 s with no error; with
  `timeout: 5000` in the object it failed after 5008 ms. Ownership is
  `"attached"`, so the default one-hour idle close does not run; an explicit
  `--idle-timeout` does (`createIdleTimer`). In Docker, `--idle-timeout=5000`
  closed the pod Chromium and the next call reconnected on `about:blank`.
- **F7. Where code runs.** `browser_navigate` and the other tools drive
  Chromium in the pod. `browser_run_code_unsafe` runs JavaScript in the local
  MCP process, with the rights of the workstation user (Docker: same PID as
  the MCP). The MCP lists 25 tools, including that one, and has no flag that
  hides a tool. Output files (snapshots, screenshots) are written on the
  workstation, in `.playwright-mcp/` under the MCP's working directory, which
  the MCP marks with its own `.gitignore`.
- **F8. Caddy as the proxy.** `caddy:2.11.9-alpine`, index digest
  `sha256:003a97808e781aa9f7e75cc2f43d34d461099031faf5e20faefb9f61126836f0`
  (Docker Hub tag pushed 2026-11-13; Caddy v2.11.9 released 2026-11-05;
  `linux/amd64` and `linux/arm64`). `reverse_proxy` proxies WebSocket
  upgrades. `{$VAR}` is substituted when the Caddyfile is parsed. The
  `header` matcher is an exact match unless the value starts or ends with `*`,
  which makes it a prefix, suffix or any-value match
  ([matchers.go at v2.11.9](https://github.com/caddyserver/caddy/blob/v2.11.9/modules/caddyhttp/matchers.go)).
  A token of `*` would therefore admit any bearer. Caddy writes no access log
  without the `log` directive; with it, `Authorization` is redacted
  ([log](https://caddyserver.com/docs/caddyfile/directives/log)). Global
  `admin off`, `auto_https off` and `persist_config off` exist
  ([options](https://caddyserver.com/docs/caddyfile/options)). No other
  in-repo app uses Caddy; the only proxy sidecar here is oauth2-proxy
  (OneTimeSecret), which checks OIDC sessions, not a static bearer.
- **F9. Secret path.** `platform-apps` already has the `eso-sops` SecretStore
  (`argocd/bootstrap/eso-sops/secretstores.yaml`). LiteLLM is the pattern to
  copy: a `secretsPath` with a `*.yaml.example` template and an
  `esoSecretsPath` with an `ExternalSecret` (`extract.key:
  platform-apps/<name>`, `refreshInterval: 1h`). The ApplicationSet adds
  `esoSecretsPath` as a source of the app's own Application
  (`argocd/bootstrap/applicationset.yaml`, `$secretsPath`), so the
  ExternalSecret appears only once the row is on. The path needs
  `external_secrets_enabled` and `eso_sops_provider_enabled`
  (`terraform/argocd.tf`). Reloader watches `platform-apps`.
- **F10. Who can read a Secret in `platform-apps`.** Argo CD, ESO, the
  Reloader Role, pocket-id-operator (cluster-wide Secret read,
  [secret-exceptions.md](../agents/secret-exceptions.md)), and any principal
  that can create or change a Pod in `platform-apps`
  ([shared-namespaces.md](../agents/shared-namespaces.md)).
- **F11. Profiles.** `argocd_features_profile` defaults to `prod`
  (`terraform/variables.tf`), so a row in `features.prod.yaml` turns the app on
  for every consumer on that profile. `argocd_app_enable_overrides` turns a row
  on for one cluster only (ADR-038).
- **F12. Tailscale Ingress.** Apps here publish through `className: tailscale`
  with `tls.hosts: "<name>{{ .Values.global.tsSuffix }}"` (Atuin, T3 relay).
  The proxy pod runs in `tailscale-system`; `terraform/network-policies.tf`
  has an allow rule for each such app in `platform-apps`. Tailscale Serve
  proxies with Go `httputil.ReverseProxy`, which carries upgrades
  ([serve.go](https://github.com/tailscale/tailscale/blob/main/ipn/ipnlocal/serve.go));
  this was not run through an Ingress (T3). The module does not manage the
  tailnet ACL; ADR-021 records that, and no `tailscale_acl` resource exists
  today.
- **F13. Prod cluster.** Workers have 2 vCPU and 8 GiB. ADR-057 F9 found
  PodSecurity `baseline` in `jellyfin`; the level in `platform-apps` is checked
  by T2. ADR-058 A4 measured 233 MiB for one simple session and 620 MiB for one
  heavy page, all in one shared Chromium; here every client gets its own
  Chromium process (F4), so T7 measures again.
- **F14. Playwright as is is dangerous on prod.** Checked read-only on the
  owner's prod cluster, 2026-12-31:
  - The CNI is flannel (`ghcr.io/siderolabs/flannel:0.28.9`, the Talos
    default) with `kube-proxy` v1.36.0. Flannel does not enforce
    NetworkPolicy, and the cluster has no NetworkPolicy object.
  - Pod CIDR is `10.244.0.0/16` (a `/24` per node) and the Service CIDR holds
    `10.96.0.1` (API) and `10.96.0.10` (CoreDNS), both inside `10.0.0.0/8`.
    The nodes sit on a home-LAN RFC 1918 subnet.
  - `platform-apps` has no PodSecurity label, so the cluster default applies.

  So a browser pod reaches every pod and Service in every namespace, the
  Kubernetes API, the kubelets, the nodes' LAN and whatever is routed from it,
  and the internet. Playwright gives no protection of its own: "Playwright MCP
  is **not** a security boundary", and `--allowed-origins` /
  `--blocked-origins` are not one either and do not affect redirects (ADR-058
  F6). The browser is driven by an agent that reads untrusted pages. A page
  can tell the agent to open an internal address, read the answer, and then
  open an attacker URL that carries the answer in its query: internal data
  leaves through the same browser. Today's workstation browser cannot do this,
  because it does not see the pod network. The bearer token (decision 4)
  limits who drives the browser, not where the browser goes.
- **F15. NetworkPolicy in app-template 4.6.2.** The chart renders
  `networkpolicies.<id>` with `controller`, `policyTypes` and `rules.egress`
  (`charts/common/values.yaml`, `render/_networkpolicies.tpl`). A NetworkPolicy
  is stateful: replies to allowed inbound connections pass. Loopback traffic
  between the two containers is not subject to it. CoreDNS pods carry
  `k8s-app: kube-dns` in `kube-system` (live prod). The homelab k3d sandbox
  creates NetworkPolicy objects but does not attach them, so it cannot prove a
  deny (`terraform/network-policies.tf`, header).
- **Unknown, settled by the Test plan:** whether the Tailscale Ingress carries
  the WebSocket upgrade and the bearer (T3); whether T3 Code can deny one MCP
  tool for Claude Code and for Codex (T4).

## Options

### Topology (owner chose A)
- **A. Browser server in the cluster, MCP local in T3 Code (chosen).** Output
  files stay with the agent, and LiteLLM sessions are not involved. Cost: a
  WebSocket endpoint on the tailnet, `browser_run_code_unsafe` on the
  workstation (F7), and the local MCP version is tied to the server image (F2).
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
  config is a few lines (F8).
- B. nginx (`nginx-unprivileged`). It works too, but it needs an explicit
  `Upgrade`/`Connection` block and an `envsubst` template for the token.
  **Rejected.**
- C. oauth2-proxy. It checks OIDC sessions, not a static bearer, and
  Playwright clients cannot do a browser login. **Rejected.**

### Egress (owner chose A)
- **A. Egress NetworkPolicy with the app, enforced before prod (chosen).**
  Internet only on TCP 80/443, DNS to CoreDNS, nothing private. Cost: prod
  waits for a CNI that enforces NetworkPolicy (ADR-019 decision 4: a separate
  CNI ADR); sites on other ports do not load.
- B. Accept the reach after T10 records it. **Rejected** by the owner (F14).
- C. `--blocked-origins` for private ranges. Not a boundary, and redirects
  bypass it (F14). **Rejected.**
- D. iptables in the pod's network namespace from an init container. It would
  work on flannel, but it needs `NET_ADMIN`, which PodSecurity `baseline`
  does not allow, so the app would move to its own namespace with a
  PodSecurity exception, its own SecretStore and a Reloader namespace.
  **Rejected** for the cluster-wide path of A.

### Where prod turns it on
- **A. `argocd_app_enable_overrides` in the owner's private deployment
  (chosen).** Only the owner's prod cluster gets it, after its secret exists
  (F11, ADR-038 pattern).
- B. `features.prod.yaml`. Every consumer on the `prod` profile would get an app
  whose `proxy` never starts without its secret. **Rejected.**

## Decision

1. **Topology and trust (owner).** Run a Playwright server in the cluster
   that only a bearer-token proxy can reach. Publish that proxy on the tailnet
   through a Tailscale Ingress. T3 Code runs Playwright MCP locally over stdio
   and connects to the proxy. No MCP server is published.
2. **Argo row `app-playwright-server`** in `argocd/config/features.yaml`:
   chart `app-template` **4.6.2**, `valuesPath: argocd/apps/playwright-server`,
   `secretsPath: argocd/apps/playwright-server/secrets`, `esoSecretsPath:
   argocd/apps/playwright-server/externalsecrets`, `namespace: platform-apps`,
   `createNamespace: "false"`, `autoSync: "true"`, wave `10`,
   `enabled: "false"`. It has no `pocketIdClient`, `waitForCrds` or `homepage`
   key. No profile overlay lists it.
3. **Namespace `platform-apps`,** next to ADR-058. No other app depends on this
   service, so it does not belong in `platform-system` (ADR-019). The SecretStore
   and the Reloader watch already exist there (F9). The token can be read by
   the principals in F10; no other workload mounts it.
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
     `Host` to `127.0.0.1:3000`. No `--unsafe` (F4). `--max-clients=3` bounds
     memory; T7 checks the limit against three Chromium processes.
     Volumes: `emptyDir` at `/home/node` and `/tmp`, 1 GiB `sizeLimit` each, no
     `/dev/shm` volume (ADR-058 A3). Probes: `exec` `node -e` connecting to
     `127.0.0.1:3000`, because a kubelet TCP probe uses the pod IP and the
     server listens on loopback. Requests `100m`/`256Mi`, limits `2`/`2Gi`,
     checked by T7.
   - **Container `proxy`:** image `caddy:2.11.9-alpine` with the F8 digest.
     `PLAYWRIGHT_SERVER_TOKEN` comes from a required `secretKeyRef` (Secret
     `playwright-server`, key `PLAYWRIGHT_SERVER_TOKEN`), so the container
     does not start without it. The command refuses any token that is not 64
     lowercase hex characters, which also rules out the wildcard forms of F8:

     ```yaml
     command: ["/bin/sh", "-c", "printf %s \"$PLAYWRIGHT_SERVER_TOKEN\" | grep -Eqx '[0-9a-f]{64}' || { echo 'PLAYWRIGHT_SERVER_TOKEN must be 64 lowercase hex characters' >&2; exit 1; }; exec caddy run --config /etc/caddy/Caddyfile --adapter caddyfile"]
     ```

     `XDG_CONFIG_HOME` and `XDG_DATA_HOME` point at `emptyDir` volumes.
     Requests `10m`/`32Mi`, limits `500m`/`128Mi`. Probes: `httpGet /healthz`
     on `8080`. The Caddyfile is the app-template ConfigMap
     `app-playwright-server` (the name `helm template` gives for one
     `configMaps` entry), mounted at `/etc/caddy/Caddyfile`:

     ```caddy
     {
       admin off
       auto_https off
       persist_config off
     }
     :8080 {
       log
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

5. **Egress NetworkPolicy (owner, F14).** The app's values carry
   `networkpolicies.main` (`controller: main`, `policyTypes: [Egress]`), so the
   policy exists whenever the app exists, independent of
   `network_policies_enabled`. It allows only:
   - UDP and TCP `53` to pods `k8s-app: kube-dns` in namespace `kube-system`;
   - TCP `80` and `443` to `ipBlock 0.0.0.0/0` except `0.0.0.0/8`,
     `10.0.0.0/8`, `100.64.0.0/10`, `127.0.0.0/8`, `169.254.0.0/16`,
     `172.16.0.0/12` and `192.168.0.0/16`.

   No IPv6 rule, so IPv6 egress is denied. This covers pods, Services (the
   policy applies after `kube-proxy` translates a ClusterIP to a pod IP), the
   API, nodes, the LAN and the tailnet range (F14). Ingress is not part of this
   policy; the Tailscale allow rule of decision 12 stays where it is. This is
   the first egress rule in the repo, and it lives with the app rather than in
   `terraform/network-policies.tf` because it is a precondition of this app,
   not part of the shared-namespace default (ADR-019).
6. **Network path.** T3 Code →
   `wss://playwright-server.<tailnet>.ts.net/?browser=chromium&launch-options=%7B%22channel%22%3A%22chromium%22%7D`
   (F5; TLS ends at the Tailscale proxy pod) → Service `app-playwright-server`
   ClusterIP port `8080`, plain HTTP inside the cluster → Caddy (bearer check)
   → `127.0.0.1:3000`. The Ingress follows the T3 relay shape:
   `className: tailscale`, `tls.hosts: "playwright-server{{ .Values.global.tsSuffix }}"`.
   A pod in the cluster also needs the token: the Service port is Caddy, not
   the server. This closes the in-cluster gap that ADR-058 accepted.
7. **Secret (ADR-052 path).** `argocd/apps/playwright-server/secrets/sopssecret-playwright-server.yaml.example`
   is the template (`PLAYWRIGHT_SERVER_TOKEN: '{{ template "hexsecret" "playwright-server" }}'`,
   64 lowercase hex characters). `externalsecrets/externalsecret-playwright-server.yaml`
   extracts `platform-apps/playwright-server` from `eso-sops`, copying the
   LiteLLM ExternalSecret. A dummy
   `examples/complete/secrets/sopssecret-playwright-server.enc.yaml` serves the
   sandbox proof. No secret appears in values, ConfigMaps or Terraform. This is
   a new Secret on the existing path, so `secret-exceptions.md` does not change.
8. **Reloader (ADR-015).** On `controllers.main.annotations`:
   `secret.reloader.stakater.com/reload: "playwright-server"` and
   `configmap.reloader.stakater.com/reload: "app-playwright-server"`. T1
   asserts that the rendered pod reads no other Secret or ConfigMap. Either
   change restarts the pod and drops open browser sessions.
9. **Enablement: the owner's prod cluster only (owner, F11).** No profile
   overlay changes. The owner's private deployment adds
   `app-playwright-server` to `argocd_app_enable_overrides`. **Precondition:**
   the prod cluster enforces NetworkPolicy egress (the CNI ADR of ADR-019
   decision 4 is implemented). Until then the override is not added and the
   app stays off on prod. Order on prod and on a DR rebuild:
   1. NetworkPolicy is enforced. ESO and eso-sops-provider are on, and the
      `platform-apps` SecretStore is `Ready`.
   2. The encrypted file is in the private secrets repo, at the revision the
      provider reads.
   3. Add the override and apply. The row syncs and creates the ExternalSecret.
   4. ExternalSecret `Ready` → Secret exists → `proxy` starts → pod `Ready`.
   5. T3 and T10 on prod, then the T3 Code entry of decision 10.

   If the Secret is missing or invalid, `proxy` does not start: the endpoint
   fails closed. If the provider fails later, the Secret already issued stays
   and the pod keeps running on it.
10. **T3 Code config (outside this repo).** The owner keeps two files in
   `~/.config/t3-mcp/`, mode `0600`: `playwright-server-token` (the token) and
   `playwright-server.json` (no secret):

   ```json
   {"browser": {"remoteEndpoint": {
     "endpoint": "wss://playwright-server.<tailnet>.ts.net/?browser=chromium&launch-options=%7B%22channel%22%3A%22chromium%22%7D",
     "timeout": 30000}}}
   ```

   and adds one entry to the T3 Code environment (T3 Code's MCP server
   settings, not a file in this repo):

   ```json
   "playwright": {
     "command": "sh",
     "args": ["-c", "PLAYWRIGHT_MCP_REMOTE_HEADERS=\"Authorization: Bearer $(cat \"$HOME/.config/t3-mcp/playwright-server-token\")\" exec npx -y @playwright/mcp@0.0.88 --config \"$HOME/.config/t3-mcp/playwright-server.json\" --idle-timeout=600000"]
   }
   ```

   `timeout` makes a client over capacity fail after 30 s instead of waiting
   (F6). `--idle-timeout=600000` frees a pod browser after 10 idle minutes
   (F6). A missing token file sends `Bearer ` and gets `401`. Where T3 Code
   lets an agent deny one MCP tool, `browser_run_code_unsafe` is denied (T4
   records whether Claude Code and Codex honour it). The MCP version is bumped
   with the image tag, always both (F2). A runbook
   `docs/runbooks/playwright-server-t3-code.md` records both files and the
   entry with placeholders (ADR-034), and the rotation of decision 11.
11. **Rotation.** (1) Put a new token into the secrets repo. (2) Force-sync
    the ExternalSecret, or wait for its `1h` refresh. (3) Reloader restarts the
    pod; open sessions drop, and the old token gets `401`. (4) Replace the
    local token file atomically (write a temporary file, then `mv`). (5)
    Restart the MCP in T3 Code, since it reads the header only at start (F6).
12. **Terraform.** No `*_enabled` flag and no `examples/` variable: Terraform
    owns no object the app needs. One allow rule
    `playwright_server_allow_ingress` in `terraform/network-policies.tf`, gated
    on `network_policies_enabled`. It admits TCP `8080` to pods labelled
    `app.kubernetes.io/instance: app-playwright-server` from namespace
    `tailscale-system`. It is the second entry in the file comment's exception
    list, after ADR-058.
13. **OIDC / Pocket ID: evaluated, not used.** No person logs in, and a
    Playwright client cannot follow an OIDC redirect. The bearer token is the
    gate. No group, client, Homepage tile or `*-oidc` Secret.
14. **Rollback.** There is no data and nothing to migrate. (1) Remove the T3
    Code entry and delete both local files. (2) Remove the override and apply;
    wait until the Application is gone. (3) Delete the Deployment, Service,
    Ingress, ConfigMap, NetworkPolicy, ServiceAccount, ExternalSecret and Secret by hand
    (`preserveResourcesOnDeletion`, as ADR-058 decision 11). (4) Remove the
    token from the secrets repo. (5) Remove any `playwright-server` device left
    in the Tailscale admin console.

### Implementation touchpoints

- `scripts/check-playwright-server.sh`, wired into `helm-charts.yaml` (both
  path filters), in the style of `check-playwright-mcp.sh`: object names, both
  digests, `--host=127.0.0.1`, no `--unsafe`, the token check in the `proxy`
  command, the Service port is the Caddy port, the Reloader annotation matches
  the rendered Secret and ConfigMap names, the Ingress host, the egress
  NetworkPolicy (DNS rule, TCP 80/443, every `except` range of decision 5, no
  IPv6 rule), and that no profile overlay enables the row.
- `scripts/check-dummy-secrets.sh` (23 → 24 dummy files) and
  `scripts/test-secrets-init.sh` (22 → 23 generated files), for the new
  template and dummy file. `docs/sops-age-secrets.md` lists the new Secret.
- `terraform/tests/network_policies.tftest.hcl` covers the new rule.
- The [shared-namespace checklist](../agents/shared-namespaces.md), the
  [`adding-an-app`](../../.agents/skills/adding-an-app/SKILL.md) touchpoints, a
  `TODO.md` row, the runbook of decision 10, and a rollout plan in
  `docs/rollouts/`.

## Consequences

- **Without the egress policy the browser is a way into prod networks
  (SSRF, F14).** That is why decision 5 is a precondition, not a hardening
  step. With it, the browser reaches the internet on TCP 80/443 and nothing
  private; CoreDNS still answers internal names, but their addresses are
  denied.
- **Prod waits for a CNI ADR.** Flannel does not enforce the policy (F14). The
  app ships disabled, and prod enablement depends on an ADR that is not
  written yet: a policy agent beside flannel or a CNI replacement. That ADR
  also has to keep the existing ingress rules of `terraform/network-policies.tf`
  working.
- **Internet only means TCP 80/443.** Sites on other ports and QUIC do not
  work; Chromium falls back from QUIC to TCP.
- **The agent can run code on the workstation.** `browser_run_code_unsafe`
  runs in the local MCP process with the workstation user's rights (F7). This
  path is new for T3 Code agents. A page that steers the agent can reach it.
  Decision 10 denies the tool where T3 Code allows it; where it does not, the
  risk stays.
- **Code that a page runs stays in Chromium in the pod.** The server gets no
  `--unsafe`, so a client cannot change the browser binary or its flags (F4).
  Chromium runs without its own sandbox (F4), so the container is the only
  barrier.
- **The token is all-or-nothing.** There is one token, no per-agent identity,
  and Caddy's access log records connections, not agents. A leaked token gives
  full browser access from anywhere on the tailnet that can reach the device.
  Rotation restarts the pod (decision 11). Caddy compares the header as a
  plain string, not in constant time.
- **Version lock.** The local MCP must match the server image's
  `playwright-core` `major.minor` (F2). Bumping one without the other gives
  every agent a version-mismatch error.
- **Capacity is three browsers.** Each T3 Code thread with the MCP open holds
  one Chromium until it is idle for 10 minutes or exits. A fourth fails after
  the 30 s `timeout` (F6). A pod restart ends every open session; the next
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
then on prod after the owner's go. The sandbox proof uses one temporary branch
that is never merged: it adds `app-playwright-server` to the sandbox's
`argocd_app_enable_overrides` and points `secrets_repo_branch`
(`examples/complete/main.tf`, default `master`) at itself, so the dummy Secret
is read from that branch. Afterwards both point back at `master`
(`testing-app-changes`, step 8).

- **T1. Render.** `helm template` gives the ServiceAccount, Service,
  Deployment, ConfigMap `app-playwright-server` and Ingress, and the
  ExternalSecret path renders, and the egress NetworkPolicy matches decision
  5. The pod reads only `playwright-server` and that
  ConfigMap. `check-playwright-server.sh`, `check-dummy-secrets.sh` and
  `test-secrets-init.sh` pass.
- **T2. Health.** The Application is `Synced`/`Healthy`, the ExternalSecret is
  `Ready`, and both containers are `Ready` with zero restarts after 10 minutes.
  Record the PodSecurity level of `platform-apps` and that the pod is admitted.
- **T3. Auth and WebSocket over the tailnet.** From the workstation over real
  `wss://` with a valid certificate: no header → `401`; wrong token → `401`;
  right token → `101`, and a `playwright-core` `1.67.0-alpha-2026-12-17` script
  `connect`s with the decision 6 URL, opens a page and reads its title. `101`
  alone is not a pass: it comes before Chromium launches. The Caddy log shows
  the requests with `Authorization` redacted. **Gate:** if the Tailscale proxy
  does not carry the upgrade, stop and return to the owner.
- **T4. T3 Code end to end.** With the decision 10 files and entry, one Claude
  Code agent and one Codex agent each run `browser_navigate` and then
  `browser_snapshot` with a `filename`. The page content is right, the file is
  on the workstation, and the pod log shows a launch. Record each agent's tool
  list and whether a deny for `browser_run_code_unsafe` takes effect.
- **T5. Version mismatch.** A `1.66.1` client gets the mismatch error, not a
  hang. This proves the error agents see after a one-sided bump.
- **T6. Idle and capacity.** Through T3 Code, record that the pod Chromium
  closes after 10 idle minutes and that the next call reconnects. With three
  clients open, a fourth fails after about 30 s, and connects once a slot is
  free.
- **T7. Memory.** Working set idle, with one heavy page, and with three
  clients (three Chromium processes). Set requests and limits from these
  numbers.
- **T8. In-cluster.** From another pod in `platform-apps`, the Service without
  the token gets `401`. Port `3000` on the pod IP is refused.
- **T9. Token and rotation.** A Secret with an empty value or `*` keeps
  `proxy` from starting. Decision 11: the old WebSocket drops, the old token
  gets `401`, the new one works, and T3 Code browses again after the MCP
  restart. A Caddyfile change also restarts the pod.
- **T10. Egress deny (prod, after the CNI ADR).** Before the T3 Code entry is
  added, through the server: one public HTTPS site loads; the Kubernetes API,
  a ClusterIP Service, a pod IP, a node address, one LAN address and one
  tailnet address all fail; a public site on a port other than 80/443 fails.
  **Gate:** any private address that loads stops prod enablement. The k3d
  sandbox cannot prove a deny (F15), so T1 only checks the rendered policy
  there.
- **T11. Ingress rule.** `terraform plan` with the default flag shows no
  change; with `network_policies_enabled = true` it shows the decision 12
  rule.
- **T12. Rollback.** Decision 14 leaves no object, no Secret and no Tailscale
  device.
