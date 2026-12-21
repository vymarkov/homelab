---
name: setup-cluster
description: Use when setting up a k8s-homelab cluster for the first time — a fresh clone, a new machine with only Docker and DevPod, "set up my cluster", "bootstrap", "first run", or no age key or cluster secrets yet.
---

# Setting up the first cluster

## Overview

Takes a machine with only Docker and DevPod to a local k3d cluster inside a
DevPod workspace, with Argo CD, Pocket ID and the apps the human picks
([apps.md](apps.md)). The human does only what needs their accounts, a browser
or sudo. You do the rest and check each step before the next.

Scope: a first-look homelab through `examples/complete`, with secrets in SOPS
+ age. Argo CD reads them from a new empty repo of the human's own on any Git
host (no fork; [repo.md](repo.md)). VPS and existing clusters come later.

## Rules

1. **No secret in chat, output or argv.** Never print or log a secret, and
   never ask the human to paste one into chat. Generated values go through
   pipes (`sops set --value-stdin`). The human types theirs into the `sops`
   editor in their own terminal.
2. **Human-only commands go out as one copy-paste block:** anything needing
   sudo, a browser or a password. Wait for "done", then
   run the check yourself.
3. **Check before moving on.** A failed check stops the run: report where, why, and the fix.
4. **Push only to `origin`, the human's own repo, and only the files step 6 lists.**
5. **Commands run in the workspace:** `ssh homelab.devpod 'cd /workspaces/homelab
   && bash -s' <<'EOF'` (prerequisites.md). Below they omit that wrapper.

## Steps

| # | Step | Where | Done when |
| --- | --- | --- | --- |
| 1 | Workspace, tools, Tailscale | [prerequisites.md](prerequisites.md) | `ssh homelab.devpod` works and every check there passes |
| 2 | Choose the apps | below | the human chose |
| 3 | Store setup | [sops-age.md](sops-age.md), section "Store setup" | `AGE_RECIPIENT` is exported |
| 4 | Your repo | below, [repo.md](repo.md) | `origin` is the human's repo, the homepage Secret decrypts with your key, app toggles agree |
| 5 | Terraform inputs | [sops-age.md](sops-age.md), section "Terraform inputs"; Hermes: apps.md | no required field is missing and `Tailscale OAuth OK` |
| 6 | Commit and push | below | `origin` has the commit on the branch Argo CD reads |
| 7 | Cluster and provision | below | provision succeeds; Pocket ID and every chosen app are Synced and Healthy |
| 8 | Hand over | below | the human has the URLs and the next steps |

## 2. Choose the apps

Secrets are encrypted in the repo to an age key in `~/.config/sops/age/keys.txt`,
its only copy, which the human backs up. Ask which apps to run:
[apps.md](apps.md#ask-skillmd-step-2).

## 4. Your repo

Argo CD syncs the apps and your encrypted secrets from Git. The public repo
holds no `*.enc.yaml` and no `.sops.yaml`, so they go to a new empty repo of
the human's own: [repo.md](repo.md) picks the host, makes the token, sets
`origin` and checks it.

Start each command in steps 4–6 with sops-age.md's "key env" line.

```bash
[ -f .sops.yaml ] && mise exec -- yq -i '.creation_rules[].age = strenv(AGE_RECIPIENT)' .sops.yaml
f=argocd/apps/homepage/sopssecret-homepage-auth.enc.yaml
{ [ -f "$f" ] && mise exec -- sops -d "$f" >/dev/null 2>&1; } && echo OWN || echo NEW
```

| Result | Action |
| --- | --- |
| `OWN` | Keep every `*.enc.yaml`; they are already yours. |
| `NEW` | Run `find argocd -name '*.enc.yaml' -delete && mise exec -- just secrets-init` (it also writes `.sops.yaml` when missing). Delete **all** of them together, never one at a time: role and URI files are pairs. |

Point Argo CD at your repo: in `examples/complete/main.tf`, inside
`module "k8s"`, set `argocd_github_repo_url` to the clone URL from repo.md,
`argocd_code_revision` to the branch step 6 pushes (`master`) and
`argocd_repo_username` to the host's value in repo.md. Edit or add each
literal. Never add a `variable` block (AGENTS.md).

Write the app choice from step 2: [apps.md](apps.md#apply-skillmd-step-4).

Check: `secrets-init` prints `skipped 0`, and the `sops -d` above prints `OWN`.

## 6. Commit and push

Only `.sops.yaml` and `argocd` go to Git. Terraform reads `examples/complete/*`
from the workspace, so they stay uncommitted. `.gitignore` hides `*.enc.yaml`
on purpose upstream; your own repo must carry them, so they are added with `-f`.

```bash
git add .sops.yaml argocd
find argocd -name '*.enc.yaml' -print0 | xargs -0 git add -f --
for f in $(find argocd -name '*.enc.yaml'); do grep -q '^sops:' "$f" || echo "NOT ENCRYPTED: $f"; done
[ "$(find argocd -name '*.enc.yaml' | wc -l)" = "$(git ls-files argocd | grep -c 'enc\.yaml$')" ] || echo "MISSING FROM THE COMMIT"
git commit -m "chore(secrets): own age key and encrypted secrets"
git push origin HEAD:master   # replace master with argocd_code_revision
test "$(git ls-remote origin refs/heads/master | cut -f1)" = "$(git rev-parse HEAD)" && echo PUSHED
```

Ask before pushing unless the human's prompt already allowed it. Any
`NOT ENCRYPTED` or `MISSING` line stops the run. A failed push is the token (`403`: it is
read-only) or the credentials block in repo.md.

## 7. Cluster and provision

```bash
cd "$(git rev-parse --show-toplevel)"   # $PWD/kubeconfig matches only from here
mise exec -- just k3d-up                # cluster homelab-sandbox (K3D_CLUSTER_NAME overrides)
KUBECONFIG=$PWD/kubeconfig mise exec -- printenv KUBECONFIG   # $PWD/kubeconfig while .env keeps it commented
KUBECONFIG=$PWD/kubeconfig mise exec -- kubectl get nodes   # Ready
```

Then run the provision command at the end of sops-age.md, detached
(prerequisites.md): 15–30 minutes. Its `AWS_*=unused` stops the
`aws` provider failing on empty backup keys (`No valid credential sources
found`); drop it once [PR #200](https://github.com/vymarkov/k8s-homelab/pull/200)
is merged. Run it **once**: fix a failure's cause first. Each new environment
name issues about 10 certificates and Let's Encrypt allows 50 per tailnet a
week, so a rerun keeps the name ([docs/agents/tailscale-certificates.md](../../../docs/agents/tailscale-certificates.md)).

Check: `KUBECONFIG=$PWD/kubeconfig mise exec -- kubectl get applications -n argocd`
shows `platform-pocket-id` and every app chosen in step 2 as `Synced` and
`Healthy`; an app you turned off has no Application.

## 8. Hand over

Give the human:

- the Argo CD URL: `mise exec -- terraform -chdir=examples/complete output -raw argocd_url`,
  and for them to run, `… output -raw argocd_admin_password`
- the app URLs: `KUBECONFIG=$PWD/kubeconfig mise exec -- kubectl get ingress -A`
  (each `https://<host>`)
- the next step: a Pocket ID passkey account, [docs/pocket-id-account.md](../../../docs/pocket-id-account.md)
- the backup reminder: the age key (`~/.config/sops/age/keys.txt`) is the only
  way to decrypt the cluster secrets
- later updates: [repo.md](repo.md#updates-later-same-workspace), from this workspace only
- teardown, only if the human asks: `devpod delete homelab` on the host removes
  the workspace with its cluster and state; its three `*-default-…` Docker
  volumes stay (`docker volume ls -f dangling=true`, remove by name, no `prune`).
  Tailscale devices and the OAuth client stay until the human removes them.
  Cluster only: `just destroy`.

## Common mistakes

| Symptom | Cause | Fix |
| --- | --- | --- |
| provision hangs at `argocd app wait platform-pocket-id`; SopsSecrets fail to decrypt | someone else's `*.enc.yaml`, the repo URL still the public one, or no push | steps 4 and 6 |
| Argo CD apps `Unknown`, `authentication required` or `repository not found` | `argocd.github_token` empty or wrong, or `argocd_repo_username` wrong for the host | repo.md, then rerun `just provision` once |
| Tailscale `403` / `requested tags are invalid` | missing `tagOwners` or OAuth client scopes | prerequisites.md, Tailscale |
| `Pocket ID MagicDNS not reachable` | this machine is not on the tailnet, or HTTPS certificates are off | prerequisites.md, Tailscale |
| `coder_external_auth_enabled requires …` | Coder on without a GitHub App | turn Coder off (apps.md) |
| `backstage_enabled requires argocd_github_token` | Backstage on without a GitHub-hosted repo and its token | turn Backstage off (apps.md) |
| an app Degraded or missing its Secret, e.g. `hermes-leader` | its Terraform literal and Argo CD row disagree | apps.md, Apply |
| `curl: (28)` loops at `Waiting for …/healthz` | Let's Encrypt `429`: certificate limit for the tailnet | `kubectl logs -n tailscale-system <ts-argocd-… pod> \| grep rateLimited`; wait for its "retry after" time, then rerun once. Never recreate the cluster |
| no `.env`, or it still has empty values | `mise exec` runs, but every `[env]` value it sets is empty | `cp .env.example .env`, fill it |
| `devpod up` fails, `Cannot connect to the Docker daemon`, or `ssh homelab.devpod` does not resolve | Docker or the colima VM stopped, no `docker` provider, or no SSH block | prerequisites.md, Workspace |
| `command not found: terraform` or `just`, or the repo is missing | the command ran on the host | run it through `ssh homelab.devpod` (rule 5) |
| `Error locating chart oci://ghcr.io/…: unexpected end of JSON input` | the DevPod `credsStore` hands Terraform's Helm client a GHCR token that fails on public charts | rerun with `DOCKER_CONFIG` pointing at a dir whose `config.json` is `{}` ([rebuilding-a-sandbox](../rebuilding-a-sandbox/SKILL.md) step 6) |
| `kubectl get nodes` is empty, the node log loops on `Waiting for containerd startup` and `too many open files` | the host's inotify limit is used up by other k3d clusters and containers | the human, on the host: `sudo sysctl fs.inotify.max_user_instances=8192` (add it to `/etc/sysctl.d/` to keep it), then `k3d cluster delete <name>` in the workspace and rerun `just k3d-up` |
