# Checking web UIs on the k3d sandbox

How to open a Tailscale-published UI on this repo’s local k3d cluster
(`homelab-sandbox`) and sign in through Pocket ID with an emailed login code.

Hard rules: never `just destroy` / `just k3d-down`; never delete the cluster or
Tailscale devices; never print secrets, tokens, or the SOPS age key; never
target prod/DR; always `just provision homelab-sandbox-101` (the worker env
name), never bare `just provision`; do not add Tailscale Ingresses or certs
for Mailpit.

## Hostnames

Pattern: `https://<app>-<env>.<tailnet>.ts.net` (prod omits `-<env>`).

This lab’s tailnet is `tailc64409`. Sandbox env `homelab-sandbox-101`:

| App | Hostname |
| --- | --- |
| Homepage | `https://homepage-homelab-sandbox-101.tailc64409.ts.net` |
| Pocket ID | `https://pocket-id-homelab-sandbox-101.tailc64409.ts.net` |
| Argo CD | `https://argocd-homelab-sandbox-101.tailc64409.ts.net` |
| Coder | `https://coder-homelab-sandbox-101.tailc64409.ts.net` |
| Backstage | `https://backstage-homelab-sandbox-101.tailc64409.ts.net` |

Confirm with `kubectl get ingress -A`. These names are **tailnet-only**. A
Cursor **cloud** box is not on the tailnet. The **sandbox worker** is (or
reaches them through the same path as `kubectl`).

Users: Pocket ID is passkey-first; humans are created at `/setup`. See
[pocket-id-account.md](pocket-id-account.md). The login email used in this lab
is `vitaly@lazyorange.xyz`. Mailpit accepts any recipient; the account must
already exist in Pocket ID for Email Login to send a code.

## Mailpit (ADR-023)

k3d-only SMTP catcher in `platform-system` (ClusterIP, no Ingress). Terraform
in `examples/complete/` (`mailpit_enabled`, default true on that root).

```bash
eval "$(just k3d-env)"
kubectl -n platform-system port-forward svc/mailpit 8025:8025 >/tmp/mailpit-pf.log 2>&1 &
echo $! > /tmp/mailpit-pf.pid
scripts/mailpit-otp.sh --purge
# request a code in the SAME browser session, then:
scripts/mailpit-otp.sh vitaly@lazyorange.xyz
# cleanup
kill "$(cat /tmp/mailpit-pf.pid)" 2>/dev/null || true
```

Codes are bound to the browser session that requested them. Do not reuse a
code from another window.

## Headless browser on the worker

Node is already on the image (`node`, `npx`). Chromium is **not** a system
package.

1. Pin: `npx -y @playwright/mcp@0.0.83 --help`
2. Browser: `npx -y playwright install chromium` (user cache under
   `~/.cache/ms-playwright`). `--with-deps` needs root for apt. On this
   worker `sudo` is unavailable and headless Chromium fails with missing
   `libnspr4.so`. Use `mcr.microsoft.com/playwright:v1.56.1-noble` with
   `--network host` (the worker is on the tailnet; the Cursor cloud box is
   not). Cursor’s Playwright MCP namespace in this session looks for
   `/opt/google/chrome/chrome`, which is not installed.
3. MCP config: committed [`.cursor/mcp.json`](../.cursor/mcp.json) (same
   place as `argocd-mcp`; no secrets):

```json
"playwright": {
  "command": "npx",
  "args": ["-y", "@playwright/mcp@0.0.83", "--headless", "--isolated"]
}
```

A Cursor agent on this worker invokes it as MCP tools in the `Playwright`
namespace (`browser_navigate`, `browser_snapshot`, `browser_click`,
`browser_fill_form`, `browser_take_screenshot`, …). This session may already
expose that namespace from Cursor’s hosted Playwright; the local server is
what a future agent on the worker starts via `mcp.json`.

If MCP tools are missing, run a one-off script with the Playwright library
instead of installing extra packages.

## Pocket ID Email Login

1. Port-forward Mailpit; `--purge`.
2. Open the app URL (Homepage auto-redirects to Pocket ID with
   `HOMEPAGE_OIDC_AUTO_LOGIN=true`).
3. On Pocket ID, open **Alternative Sign In Methods**, then **Email Login**
   (not **Login Code**, which expects a code you already have). Enter
   `vitaly@lazyorange.xyz`. After the “email sent if it exists” screen, click
   **Enter code**. The code UI is six boxes (or “I have a longer code”).
4. `scripts/mailpit-otp.sh vitaly@lazyorange.xyz` — stdout is the code only.
5. Enter the code in the **same** browser session.
6. Confirm the app dashboard (no 401, no redirect loop).

If Email Login is not shown, or the user does not exist, stop and report.
Do not create users unless that is the agreed minimal step.

## Evidence

Screenshots go under `artifacts/` (untracked; never commit). Never
screenshot or print tokens, cookies, OTP codes, or SOPS keys.

## Per-app checklist

| App | What “ok” looks like |
| --- | --- |
| Homepage (ADR-013) | Dashboard with service tiles after OIDC |
| Backstage (ADR-018) | Catalog / Home after “Sign in using Pocket ID” |
| Argo CD (ADR-012) | Applications list (OIDC or break-glass `admin` is out of scope here) |
| Coder (ADR-007) | Workspaces after Pocket ID |

## Cleanup

Kill the Mailpit port-forward. Leave the k3d cluster running.

Related: [k3d-dev-cluster.md](k3d-dev-cluster.md), [ADR-023](decisions/ADR-023-mailpit-k3d.md).
