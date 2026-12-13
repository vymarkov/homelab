# Prerequisites: workspace, tools, Tailscale, GitHub fork

Run each check yourself. When one fails, hand the human the install block
for their OS (SKILL.md rule 2), then check again.

## Workspace

The only tools the host needs are Docker and DevPod. Every pinned tool lives in
a DevPod workspace built from the repo's default `.devcontainer/devcontainer.json`
(Docker-in-Docker: k3d runs in the workspace's own daemon, so deleting the
workspace deletes the cluster). Check on the host:

```bash
docker info >/dev/null && echo DOCKER OK      # engine running; else the human starts Docker Desktop or colima
devpod version                                 # else the human installs DevPod: https://devpod.sh
devpod provider list                           # a `docker` row; else: devpod provider add docker
```

Docker on the host: Linux, `curl -fsSL https://get.docker.com | sudo sh && sudo
usermod -aG docker "$USER"` (the human logs out and back in); macOS, Docker
Desktop, or colima sized as in
[.devcontainer/README.md](../../../.devcontainer/README.md#colima-on-macos).

Create the workspace once, or reuse it if `devpod list` already has `homelab`
(~2–5 min the first time, it pulls the image):

```bash
devpod up github.com/vymarkov/homelab --id homelab --provider docker --ide none
ssh homelab.devpod 'cd /workspaces/homelab && mise --version'   # prints a version
```

If `ssh` cannot resolve `homelab.devpod`, DevPod did not write its SSH block:
`devpod up homelab --ide none` again.

**Every later command runs in the workspace, from the host,** as a script on
stdin of one ssh, never as `devpod ssh homelab -- cmd` (it drops arguments).
The quoted `'EOF'` makes the host expand nothing, so `$PWD`, `$(…)` and single
quotes reach the workspace unchanged:

```bash
ssh homelab.devpod 'cd /workspaces/homelab && bash -s' <<'EOF'
<commands>
EOF
```

The rest of this skill writes `<commands>` only. A command that runs for
minutes (provision) goes detached, then you poll its log:
`setsid nohup <cmd> </dev/null >/tmp/run.log 2>&1 &`. A plain `&` or `nohup`
dies or hangs with the ssh session. What the human types (the `sops` editor,
secrets) runs in their own terminal: `ssh -t homelab.devpod`.

`mise: command not found` in the workspace means its image predates the switch
to mise. With the human's OK (it deletes the workspace's state), rebuild once
the image build on `master` has finished: `devpod up homelab --recreate`.

The 1Password CLI is the one tool the image does not ship. On the 1Password
path, install it in the workspace from the Linux repository (last table row
below, version 2.18.0 or later, which service accounts need) before step 3 of
SKILL.md. The install uses `sudo`: hand it to the human as one block.

## CLIs

`mise.toml` (+ `mise.lock`) pins every repo CLI. Never install terraform,
sops, age, k3d, kubectl, helm, just, yq or gomplate with apt or brew. Run them
with `mise exec --`, or in an activated shell (`eval "$(mise activate bash)"`).
`mise exec` loads `.env` and its values override exported ones. If the file
is missing, run `cp .env.example .env` and fill in the values for this
environment.

| Tool | Check | Install |
| --- | --- | --- |
| mise | `mise version` | ships in the workspace; see [Workspace](#workspace) if missing |
| Repo CLIs | `mise exec -- bash -c 'terraform version && sops --version && age --version && k3d version && just --version && yq --version && gomplate --version && gh --version && kubectl version --client'` | you: `mise trust --yes mise.toml && mise install --locked` (downloads the pinned tools, ~1–2 min). It may exit 1 listing tools from your global `~/.config/mise/config.toml` that are not in `mise.lock`: not a repo failure, judge by the check |
| git identity | `git config user.email` | human: `git config --global user.name "…" && git config --global user.email "…"` |
| Tailscale | `tailscale status` | the workspace has no systemd and no browser: see [Tailscale](#tailscale) below |
| openssl | `openssl version` | ships in the workspace (`just secrets-init` needs it) |
| 1Password CLI (1Password path only) | `op --version` (2.18.0 or later) | human, with sudo: the Linux repository from https://developer.1password.com/docs/cli/get-started/ |

## Tailscale

Argo CD, Pocket ID and every app are reached over the tailnet. The provision
recipe also calls Pocket ID's MagicDNS name **from this machine**. The human
does these steps in https://login.tailscale.com/admin:

1. **DNS:** MagicDNS on, HTTPS Certificates on.
2. **Access controls:** add to `tagOwners`:
   ```json
   "tag:k8s-operator": ["autogroup:admin"],
   "tag:k8s": ["tag:k8s-operator"]
   ```
3. Open [Trust credentials](https://console.tailscale.com/admin/settings/trust-credentials)
   and select **+ Credential → OAuth**. Set **Write** for **Devices → Core**
   (`devices:core`), **Keys → Auth Keys** (`auth_keys`) and **Keys → OAuth
   Credentials** (`oauth_keys`). Under **Tags**, select `tag:k8s-operator`,
   then generate the credential. Keep the **Client ID** and **Client secret**
   to enter in your chosen secret store in step 5. The console shows the
   secret once.
   Terraform uses the OAuth Credentials scope to create the operator's
   separate client. See [Tailscale scope reference](https://tailscale.com/docs/reference/trust-credentials).
4. **Join from the workspace, the machine that runs provision.** The
   workspace has no systemd; its `node` user has passwordless `sudo`. Install
   Tailscale there with `curl -fsSL https://tailscale.com/install.sh | sh` and
   start the daemon if it is absent:

   ```bash
   sudo -n setsid nohup tailscaled --state=/var/lib/tailscale/tailscaled.state \
     --socket=/var/run/tailscale/tailscaled.sock </dev/null >/tmp/tailscaled.log 2>&1 &
   ```

   Run `sudo tailscale up --accept-dns=true` and open the login URL in a
   browser on the host if prompted. Or the human enters the OAuth secret in
   their own terminal, opened with `ssh -t homelab.devpod`:

   ```bash
   (
     set +x
     read -rs -p 'Tailscale OAuth client secret: ' ts_secret && printf '\n' &&
     [[ -n "$ts_secret" ]] &&
     sudo -n tailscale up --auth-key=file:/dev/stdin \
       --advertise-tags=tag:k8s --accept-dns=true --hostname="$(hostname)" \
       < <(printf '%s' "$ts_secret?ephemeral=true&preauthorized=true")
   )
   ```

   The tailnet policy must allow this device to reach the cluster's
   Tailscale Ingresses on TCP 443. For the headless flow, the source is
   `tag:k8s`.

### Check the machine before provision

From the shell that will run provision:

```bash
tailscale status --json | mise exec -- yq -p json -r '
  .BackendState, .CurrentTailnet.MagicDNSEnabled, .MagicDNSSuffix'
```

Expect `Running`, `true`, and the selected tailnet's `<name>.ts.net`.
On `NeedsLogin`, finish device login or approval. If the Tailscale socket
is unavailable, start `tailscaled`. For the headless flow also confirm
`tag:k8s` in `.Self.Tags`. `bash .agents/skills/setup-cluster/tailnet-name.sh`
prints the tailnet network name the path file stores.

### Check the OAuth pair

Step 5 of each path file pipes the stored client ID and secret, one per line,
into `.agents/skills/setup-cluster/check-tailscale-oauth.sh`. It asks
Tailscale for a token over `/dev/fd`, never argv, confirms all three Write
scopes and `tag:k8s-operator`, and discards the token. Continue only after
exit 0 and `Tailscale OAuth OK`; anything else is the console steps above.

## GitHub fork

Argo CD syncs your encrypted secrets from your fork. The upstream repo's
files are encrypted to the upstream owner's key. The workspace is created from
upstream, so the fork is made inside it. Run these in the workspace:

```bash
mise exec -- gh auth status    # if this fails, the human runs in their own terminal: ssh -t homelab.devpod, then gh auth login (they open the device-flow URL in a browser)
mise exec -- gh repo view "$(git remote get-url origin)" --json nameWithOwner,isFork,visibility,url
```

| Result | Action |
| --- | --- |
| `isFork: true`, owned by `gh api user -q .login` | ready |
| Upstream `vymarkov/homelab` and you are not `vymarkov` | `mise exec -- gh repo fork --remote` (the fork becomes `origin` and upstream becomes `upstream`) |
| Not a fork, but owned by `gh api user -q .login` | ready; SKILL.md step 4 treats it as a fork |

Then `argocd_github_repo_url` (SKILL.md step 4) is the fork's URL, not upstream's.

**GitHub token (human), private repo only.** Read `visibility` above; a fork
of a private repo is private too.

- `PUBLIC`: no token. Argo CD clones anonymously. Keep Backstage off
  ([apps.md](apps.md)): it needs the token.
- `PRIVATE`: a fine-grained PAT for this repo only, with *Contents:
  Read-only* (https://github.com/settings/personal-access-tokens/new). Argo
  CD clones with it, and Backstage needs it. It goes into the secret store,
  never into chat.
