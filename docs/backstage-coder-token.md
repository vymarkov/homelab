# Backstage Coder API token (ADR-024)

Long-lived Coder token that the **Backstage backend** uses on its own behalf
(`CODER_SESSION_TOKEN` / `var.backstage_coder_token`). The browser never sees
it.

Sources for the commands below: Coder **v2.37.3** (chart pin
`argocd/config/features.yaml` → `platform-coder`) — specifically
`cli/usercreate.go`, `cli/usereditroles.go`, `cli/tokens.go`,
`codersdk/apikey.go`, `coderd/rbac` role name `template-admin`, and
`docs/reference/api/templates.md`. Live behaviour (HTTP status codes, whether
`workspace:read`+`user:read` is enough without `template:read`) is
**UNVERIFIED** until test **T2** on k3d `homelab-sandbox-101`.

Never paste a real token or password into Git, chat, or `echo`/`cat`.

## 1. Prerequisites

- **Owner** of the prod Coder deployment. Open
  [https://coder.tailc64409.ts.net](https://coder.tailc64409.ts.net) and confirm
  you can administer users (Pocket ID OIDC).
- **coder CLI** logged in as that Owner, talking to the same URL.
  `devbox.json` pins `coder@2.34.7`. `--scope` / `--user` / `--lifetime`
  exist in **both** 2.34.7 and 2.37.3 (`cli/tokens.go`). Prefer a 2.37.3 CLI
  if you have one; `devbox run -- coder version` should report 2.34.7 or
  2.37.x.

```bash
devbox run -- coder version
devbox run -- coder login https://coder.tailc64409.ts.net
devbox run -- coder users show me   # confirm you are Owner
```

(`users show` **UNVERIFIED** as the exact subcommand; `coder users list` as
Owner also works.)

- **sops** + age key (`~/.config/sops/age/keys.txt` or `SOPS_AGE_KEY`).
- **just** and **terraform** via **devbox** (`devbox run -- just …`,
  `devbox run -- terraform …`). Do not run terraform from a bare shell.

Sandbox (k3d): OIDC callbacks list **only** the prod URL, so log into sandbox
Coder with a **password** user (ADR-024). Host is
`https://coder-<env>.<tailnet>.ts.net`, not the prod hostname.

## 2. Create machine user `backstage` (Template Admin)

This lab is OSS Coder. In v2.37.3:

- `--service-account` is the Premium headless path. **Do not use it here**
  unless the deployment has a Premium licence (**UNVERIFIED** on prod).
- `--login-type none` and `--disable-login` **error in the CLI**
  (`cli/usercreate.go`: deprecated, “use --service-account”). Do not pass them.
- Default login type is **password**. Generate a password, store it in a
  0600 file, never reuse it, never commit it. The CLI prints the password to
  stderr on create — send stderr to a 0600 file and shred it.

```bash
umask 077
PW_FILE=$(mktemp)
TOKEN_DIR=$(mktemp -d)
openssl rand -base64 32 >"$PW_FILE"

# stderr holds the generated-user blurb (includes the password). Do not cat it.
devbox run -- coder users create \
  --username backstage \
  --email backstage@homelab.invalid \
  --login-type password \
  --password "$(cat "$PW_FILE")" \
  2>"$TOKEN_DIR/users-create.err"

shred -u "$PW_FILE" "$TOKEN_DIR/users-create.err" 2>/dev/null || rm -f "$PW_FILE" "$TOKEN_DIR/users-create.err"
```

Site role name is `template-admin` (`coderd/rbac`: `templateAdmin = "template-admin"`).
`--roles` **replaces** all site roles (`cli/usereditroles.go`). Member is
implicit.

```bash
devbox run -- coder users edit-roles backstage --roles template-admin --yes
```

`--yes` skips the confirmation prompt (v2.37.3 `cliui.SkipPromptOption`).

Confirm (do not need the token yet):

```bash
devbox run -- coder users list --output json | jq -r '.[] | select(.username=="backstage") | {username,email,roles}'
```

(`--output json` **UNVERIFIED** live; table output is enough if JSON fails.)

### REST fallback for the user (UNVERIFIED live)

```http
POST /api/v2/users
```

JSON shape **UNVERIFIED** against a live 2.37.3 server. Typical fields:
`username`, `email`, `password`, `login_type` (`password`). Then:

```http
PUT /api/v2/users/backstage/roles
Content-Type: application/json

{"roles":["template-admin"]}
```

(`codersdk.UpdateUserRoles` → `PUT /api/v2/users/%s/roles` with
`{"roles":[...]}` — path verified in source; response **UNVERIFIED**.)

## 3. Mint the token (as Owner, for user `backstage`)

v2.37.3 `coder tokens create` flags (`cli/tokens.go`):

| Flag | Meaning |
| --- | --- |
| `-n` / `--name` | Token name (human). |
| `-u` / `--user` | Username or id. **Owner/admin only.** |
| `--lifetime` | Go duration plus `d` / `y` (examples `8h`, `30d`, `1y`). Capped by deployment max. Empty → max. |
| `--scope` | Repeatable `resource:action` (e.g. `workspace:read`). |

Stdout is **only** the raw key. Redirect it to a 0600 file; do not print it.

```bash
umask 077
TOKEN_FILE="${TOKEN_FILE:-$HOME/.cache/backstage-coder.token}"
mkdir -p "$(dirname "$TOKEN_FILE")"
: >"$TOKEN_FILE"
chmod 600 "$TOKEN_FILE"

devbox run -- coder tokens create \
  --user backstage \
  --name backstage \
  --lifetime 8760h \
  --scope workspace:read \
  --scope user:read \
  >"$TOKEN_FILE"
```

`--user backstage` is supported in v2.37.3 source. You do **not** need to
`coder login` as the machine user.

If `--scope` is rejected by an older CLI, use the REST call below (do not
mint an unscoped / `coder:all` token).

### REST fallback (path verified; body units UNVERIFIED live)

`codersdk.Client.CreateToken` → `POST /api/v2/users/{user}/keys/tokens`.
`CreateTokenRequest` JSON:

```json
{
  "token_name": "backstage",
  "lifetime": 31536000000000000,
  "scopes": ["workspace:read", "user:read"]
}
```

`lifetime` is a Go `time.Duration`. `encoding/json` encodes that as
**nanoseconds** (8760h = 31 536 000 000 000 000). If the server returns 400,
retry with seconds `31536000` — **UNVERIFIED**. Prefer the CLI.

Owner session token for this POST only: read from a file, never echo.

```bash
umask 077
# OWNER_TOKEN_FILE is your Owner session (coder login stores one; do not cat it)
curl -sS -o "$TOKEN_FILE" -w '%{http_code}\n' \
  -X POST \
  -H 'Content-Type: application/json' \
  -H "Coder-Session-Token: $(<"$OWNER_TOKEN_FILE")" \
  --data '{"token_name":"backstage","lifetime":31536000000000000,"scopes":["workspace:read","user:read"]}' \
  https://coder.tailc64409.ts.net/api/v2/users/backstage/keys/tokens
```

The 201 body is `{"key":"..."}`. Extract with jq **to a file**, not the
terminal: `jq -r .key <response.json >"$TOKEN_FILE"` after writing the
response to a file. Adjust the curl `-o` if you stored the JSON envelope.

## 4. Lifetime: 8760h default, optional raise

Already set on the Helm release (`argocd/apps/coder/values.yaml`, chart
`coder` 2.37.3):

```yaml
- name: CODER_MAX_TOKEN_LIFETIME
  value: "8760h"
- name: CODER_MAX_ADMIN_TOKEN_LIFETIME
  value: "8760h"
```

Comment there: Owner tokens use `CODER_MAX_ADMIN_TOKEN_LIFETIME`; everyone
else (including Template Admin `backstage`) uses `CODER_MAX_TOKEN_LIFETIME`.
Stock Coder admin max is 168h; this lab already raised both to one year.

**Recommended:** keep 8760h and a calendar reminder at 11 months. A 401 on
the Backstage card is the missed-rotation signal.

To allow a longer token, raise **both** env vars in
`argocd/apps/coder/values.yaml`, sync `platform-coder`, then mint a new
token with a larger `--lifetime`. A longer lifetime widens the leak window
if `backstage_coder_token` or Secret `backstage-coder` is exposed. Do not
raise this without an explicit decision.

## 5. Verify with curl (token from file / stdin, never printed)

```bash
umask 077
read -r TOKEN <"$TOKEN_FILE"   # or: TOKEN=$(<"$TOKEN_FILE")
CODER=https://coder.tailc64409.ts.net
# sandbox: CODER=https://coder-<env>.<tailnet>.ts.net

# Must succeed (2xx). Bodies go to files; only the status hits the terminal.
curl -sS -o /tmp/coder-ws.json -w 'workspaces %{http_code}\n' \
  -H "Coder-Session-Token: ${TOKEN}" \
  --get --data-urlencode 'q=owner:vymarkov' \
  "$CODER/api/v2/workspaces"

curl -sS -o /tmp/coder-users.json -w 'users %{http_code}\n' \
  -H "Coder-Session-Token: ${TOKEN}" \
  --get --data-urlencode 'q=email:"vitaly@lazyorange.xyz"' \
  "$CODER/api/v2/users"

# Write must be denied (403, or 400 without creating a template).
# Path from v2.37.3 docs: POST /api/v2/organizations/{organization}/templates
# Organization UUID: UNVERIFIED live — take it from GET /api/v2/organizations
# (Owner session), not from this scoped token if that GET is 403.
curl -sS -o /tmp/coder-tmpl.json -w 'templates %{http_code}\n' \
  -H "Coder-Session-Token: ${TOKEN}" \
  -H 'Content-Type: application/json' \
  -X POST \
  --data '{"name":"backstage-should-fail","display_name":"nope"}' \
  "$CODER/api/v2/organizations/${ORG_ID}/templates"

unset TOKEN
rm -f /tmp/coder-ws.json /tmp/coder-users.json /tmp/coder-tmpl.json
```

Expect: workspaces and users **2xx**; template POST **not 2xx**. If list
calls are 403, the token may need extra scopes (`template:read` /
`organization:read`) — **UNVERIFIED**, confirm in **T2**, do not silently
widen to Owner.

## 6. Store in SOPS, apply, Reloader, check the card

Do **not** run `sops -d` / `sops decrypt` to the terminal. Edit in place
(`sops` opens `$EDITOR` on a temp file).

**Prod** (the deployment root's `terraform.enc.tfvars`, in the private `homelab-infra` repo):

```hcl
backstage_coder_token = "…"   # paste from $TOKEN_FILE inside the sops editor
```

```bash
sops <deployment-root>/terraform.enc.tfvars
devbox run -- terraform -chdir=<deployment-root> apply
```

**DR** (only if that cluster ever runs Coder + Backstage):

```bash
# DR has no encrypted tfvars (local state, fixed test keys); set
# backstage_coder_token in that cluster's deployment root instead.
```

**k3d** (`examples/complete/secrets.enc.yaml` → `try(local.secrets.backstage.coder_token, "")`):

```yaml
backstage:
  coder_token: "…"
```

```bash
sops examples/complete/secrets.enc.yaml
devbox run -- terraform -chdir=examples/complete apply
```

Terraform writes Secret `backstage-coder` (`CODER_SESSION_TOKEN`) and
ConfigMap `backstage-coder` when
`backstage_enabled && coder_enabled && backstage_coder_token != ""`.
Reloader lists `backstage-coder` on the Backstage Deployment
(`argocd/apps/backstage/values.yaml`). The pod restarts; no manual
`kubectl rollout`. Then open the `k8s-homelab` Component: the Coder card
should list **your** running workspaces. `atuin` must stay without a card.

Shred `$TOKEN_FILE` after SOPS has the value.

## 7. Revocation and yearly rotation

`coder tokens delete` is an alias of `tokens remove` (v2.37.3). Default is
**expire** (keeps an audit row). `--delete` hard-deletes.

```bash
# After the new token works in Backstage:
devbox run -- coder tokens delete backstage
# Permanent:
devbox run -- coder tokens delete --delete backstage
```

Name lookup uses the token **name** (`backstage`, or `backstage-2027` next
year). `tokens delete` as Owner looks up **your** keys unless you pass the
raw key/id — minting with `--user backstage` stores the token **on that
user**. Listing: `coder tokens ls --all` as Owner (**UNVERIFIED** that
`--all` shows other users’ names for delete-by-name). If name lookup fails,
delete by the token id from `ls --all`.

Rotation:

1. Mint `backstage-<yyyy>` (same scopes, 8760h) into a new file.
2. Put it in SOPS, apply, wait for Reloader, confirm the card.
3. Expire the previous token.
4. Reminder at 11 months. Missed rotation → card `unauthorized` (ADR-024).
