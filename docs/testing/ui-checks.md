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

This lab’s tailnet is `<tailnet>`. Sandbox env `homelab-sandbox-101`:

| App | Hostname |
| --- | --- |
| Homepage | `https://homepage-homelab-sandbox-101.<tailnet>.ts.net` |
| Pocket ID | `https://pocket-id-homelab-sandbox-101.<tailnet>.ts.net` |
| Argo CD | `https://argocd-homelab-sandbox-101.<tailnet>.ts.net` |
| Coder | `https://coder-homelab-sandbox-101.<tailnet>.ts.net` |
| Backstage | `https://backstage-homelab-sandbox-101.<tailnet>.ts.net` |

Confirm with `kubectl get ingress -A`. These names are **tailnet-only**. A
Cursor **cloud** box is not on the tailnet. The **sandbox worker** is (or
reaches them through the same path as `kubectl`).

Users: Pocket ID is passkey-first; humans are created at `/setup`. See
[pocket-id-account.md](../pocket-id-account.md). The login email used in this lab
is `owner@example.com`. Mailpit accepts any recipient; the account must
already exist in Pocket ID for Email Login to send a code.

## Mailpit (ADR-023)

k3d-only SMTP catcher in `platform-system` (ClusterIP, no Ingress). Terraform
in `examples/complete/` (`mailpit_enabled` default `true`; set `false` to skip).

Run `just` through `mise exec --` so k3d is on PATH. The root justfile `require("k3d")` otherwise fails.

```bash
eval "$(mise exec -- just k3d-env)"
kubectl -n platform-system port-forward svc/mailpit 8025:8025 >/tmp/mailpit-pf.log 2>&1 &
echo $! > /tmp/mailpit-pf.pid
mise exec -- just mailpit-otp --purge
# request a code in the SAME browser session, then:
mise exec -- just mailpit-otp owner@example.com
# cleanup
kill "$(cat /tmp/mailpit-pf.pid)" 2>/dev/null || true
```

Never print the code. Poll Mailpit; do not assume the mail is already there.

## Headless browser on the worker

Node is already on the image (`node`, `npx`). Chromium is **not** a system
package.

1. Pin: `npx -y @playwright/mcp@0.0.83 --help` (same pin as
   [`.cursor/mcp.json`](../../.cursor/mcp.json)).
2. Browser: `npx -y playwright@1.56.1 install chromium` (user cache under
   `~/.cache/ms-playwright`). Do not run unpinned `npx playwright install`.
   `--with-deps` needs root for apt. On this worker `sudo` is unavailable and
   headless Chromium fails with missing `libnspr4.so`. Use
   `mcr.microsoft.com/playwright:v1.56.1-noble` with `--network host` (the
   worker is on the tailnet; the Cursor cloud box is not). Cursor’s
   Playwright MCP namespace in this session looks for
   `/opt/google/chrome/chrome`, which is not installed.
3. MCP config: committed [`.cursor/mcp.json`](../../.cursor/mcp.json) (same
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

Confirmed flow (Homepage OIDC). Request the code **once**, in one browser
session kept open; do not request a second code on failure.

1. Port-forward Mailpit; `mise exec -- just mailpit-otp --purge`.
2. Open Homepage (`https://homepage-homelab-sandbox-101.<tailnet>.ts.net`).
   It redirects to Pocket ID (`HOMEPAGE_OIDC_AUTO_LOGIN=true`).
3. **Alternative Sign In Methods** → **Email Login** (not **Login Code**).
4. Fill the email field (`getByLabel(/email/i)` or `input#email`), click
   `button[type=submit]`.
5. Success state shows an `<a>` **Enter code** link, not a button:
   `getByRole('link', { name: /enter code/i })`.
6. Poll `mise exec -- just mailpit-otp <email>` (stdout is the code only; do not
   log or screenshot it). The recipe only accepts a `Your <app> login code` mail (Pocket ID v3
   subject) to that recipient created at/after the poll, with a `/lc/<code>` link.
7. Click the single hidden field `input[data-slot="input-otp"]`, type the
   6 characters, then `button[type=submit]` (enabled when filled).
8. OIDC consent **Sign in to Homepage**: click **Sign in**
   (`getByRole('button', { name: /^sign in$/i })`), not **Cancel**.
9. Homepage dashboard loads. Title is `Homelab`. Confirm tiles / no 401 /
   no redirect loop.

If Email Login is not shown, or the user does not exist, stop and report.
Do not create users unless that is the agreed minimal step.

### Gotchas

- The code is bound to the browser session that requested it. Request and
  enter it in **one** Playwright/browser session. Do not `curl` Pocket ID
  to request a code.
- `POST /api/one-time-access-email` always returns **204**, even if the
  user does not exist. Sending is async; poll Mailpit.
- The user must already exist in **that cluster’s** Pocket ID. Check
  read-only with `GET /api/admin/users` using the static API key; never print the
  key.
- Each request sends one mail. Keep requests minimal. Pocket ID rate-limits
  them ("Please try again") after a few tries.
- Throwaway test users (k3d only, created for a check and deleted after):
  sign them in with an admin one-time login token instead of mail,
  `POST /api/admin/users/<id>/one-time-access-token` with `{"ttl":"15m"}`
  (static API key; Pocket ID returns a 6-character code). `/lc/<code>` only
  reaches the code-entry page: open `/login/alternative/code`, click
  `input[data-slot="input-otp"]`, type the code and submit. Pass the code
  through an env var; never print it. The owner's own account keeps
  the e-mail flow above.
- With `UI_CONFIG_DISABLED=true` (the k3d `pocket-id-smtp` ConfigMap), app
  logo and other configuration uploads return 403 `ui_config_disabled`. To
  prove file storage survives a restart, upload a user avatar instead
  (`PUT /api/admin/users/<id>/profile-picture`, static API key).
- `SMTP_FROM` must be a bare address (`noreply@mailpit.local`). Pocket ID
  rejects `Name <email>` (checked on v2.15.0; keep the bare address on v3).
- The Cursor cloud box is not on the tailnet. Run browser checks on the
  tailnet worker. If native Chromium lacks `libnspr4`, use
  `docker run --network host mcr.microsoft.com/playwright:v1.56.1-noble`
  (same 1.56.1 pin as `playwright@1.56.1` / `@playwright/mcp@0.0.83`).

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
| Forgejo (ADR-043) | Login page offers the `pocket-id` button and no register link; a `forgejo-users` member lands on Forgejo logged in (account auto-created); a non-member gets "You are not allowed to access this service" from Pocket ID |
| LiteLLM (ADR-047) | `/ui` offers Pocket ID sign-in; a `litellm-admins` member lands as admin (`PROXY_ADMIN_ID`); a non-member is refused by Pocket ID |
| Vaultwarden (ADR-041) | Login page offers only "Use single sign-on"; a verified `vaultwarden-users` member reaches the vault after the master-password step; an unverified email is rejected; a non-member is refused by Pocket ID |
| Jellyfin (ADR-056) | `/sso/OID/start/pocket-id` signs a `jellyfin-users` member in through Pocket ID (libraries appear after an administrator grants them); a non-member is refused by Pocket ID; `jf-admin` still signs in locally |
| Plex (ADR-057) | No Pocket ID: `/web` (through `kubectl port-forward` to `127.0.0.1:32400` while unclaimed) asks for a plex.tv sign-in; after the claim, the tailnet URL asks for the same account |

## Cleanup

Kill the Mailpit port-forward. Leave the k3d cluster running.

Related: [k3d-dev-cluster.md](../k3d-dev-cluster.md), [ADR-023](../decisions/ADR-023-mailpit-k3d.md).
