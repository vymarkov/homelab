# Your repo

Argo CD installs the apps from Git, and your SopsSecrets are Git files too
(`argocd/**/*.enc.yaml`). So they must be committed to a repo Argo CD can
read, and the public repo cannot hold them: it publishes templates only. The
files are encrypted to your age public key; the private key stays in
`~/.config/sops/age/keys.txt` and in the cluster, never in Git.

You need a **new empty repo of your own** on any Git host (private is best; a
GitHub fork is not needed). It becomes `origin`; the public repo stays as
`upstream`. The cluster's own Forgejo cannot host it: it does not exist yet.
Ask the human where, with your question tool: GitHub (private, Recommended),
GitLab, Gitea or Forgejo, other HTTPS host. GitHub is the tested path; the
other rows come from each host's docs and are not run end to end.

## Create the empty repo (human, in a browser)

| Host | Steps | `argocd_repo_username` |
| --- | --- | --- |
| GitHub | https://github.com/new: owner, name, **Private**; add no README, `.gitignore` or license | `x-access-token` (the default; GitHub ignores the name) |
| GitLab | **Create new** > **New project/repository** > **Create blank project**; Visibility **Private**; untick *Initialize repository with a README* | `oauth2` (any non-empty name; GitLab does not check it) |
| Gitea, Forgejo | **+** > **New Repository**; Private; leave *Initialize repository* off (not checked against the docs) | your account name (not checked against the docs) |
| Other HTTPS host | any host that takes a token over HTTPS basic auth; SSH-only hosts are not supported | the name the host asks for |

Send the human's HTTPS clone URL back to you (ends in `.git`). It is not a
secret.

## The token (human)

One token does both jobs by default: the workspace pushes with it and Argo CD
clones with it. Scope it to **read and write on this one repo**. The safer
option is two tokens: a read-only one for Argo CD (it is stored in the cluster
state) and a write one that stays in the workspace's git credentials.

- **GitHub:** fine-grained token, https://github.com/settings/personal-access-tokens/new?name=homelab&contents=write
  (Settings > Developer settings > Personal access tokens > Fine-grained
  tokens). *Repository access*: **Only select repositories**, this one.
  *Repository permissions* > **Contents**: Read and write (Read-only for the
  Argo CD token). Create the repo first: the token form lists it.
- **GitLab:** a project access token is per repo but needs Premium on
  GitLab.com. Otherwise a personal access token (avatar > **Edit profile** >
  **Access** > **Personal access tokens** > **Generate token** > **Legacy
  token**) with `write_repository` (`read_repository` for Argo CD). It is
  not limited to one project: say so, and prefer a short expiry.
- **Gitea, Forgejo:** **Settings** > **Applications** > generate a token with
  `write:repository` (`read:repository` for Argo CD). Forgejo can limit a
  token to chosen repos. Not checked against the docs.

The token is shown once. It goes to two places, both typed by the human and
neither into chat: the workspace's git credentials (next section), and
`argocd.github_token` of `examples/complete/secrets.enc.yaml` in the `sops`
editor (sops-age.md, "Terraform inputs"). That field holds the repo token of
any host; the name is historical. A public repo needs no token for Argo CD.

## Hand the token to the workspace (human, own terminal)

Run `ssh -t homelab.devpod`, then paste this. It asks for the host, the user
name and the token, stores them with `git credential approve` (file mode 0600)
and prints nothing back:

```bash
(
  set +x; umask 077
  read -r -p 'Git host (github.com, gitlab.com, git.example.com:8443): ' host
  read -r -p 'User name for it (see the table above): ' user
  read -rs -p 'Repo token (hidden): ' tok; printf '\n'
  [[ -n $host && -n $user && -n $tok ]] || { echo 'host, user name and token are all needed' >&2; exit 1; }
  git config --global credential.helper store
  printf 'protocol=https\nhost=%s\nusername=%s\npassword=%s\n\n' "$host" "$user" "$tok" | git credential approve
)
```

## Set origin and check (you)

```bash
git remote get-url origin | grep -q 'vymarkov/homelab' && git remote rename origin upstream
git remote add origin <the clone URL>
GIT_TERMINAL_PROMPT=0 git ls-remote origin >/dev/null 2>&1; echo "ls-remote exit $?"
```

Exit `0` is good, and an empty repo prints nothing. `128` means the URL or the
credentials are wrong: ask the human to rerun the block above. The write
permission is tested by the push in SKILL.md step 6 (`403` there means the
token is read-only). Keep Backstage off unless the repo is on GitHub: it
reuses the token for its catalog file (apps.md).
