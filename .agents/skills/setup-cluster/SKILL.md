---
name: setup-cluster
description: Use when setting up a k8s-homelab cluster for the first time — a fresh clone or fork, a new machine with only Docker and DevPod, "set up my cluster", "bootstrap", "first run", no age key or cluster secrets yet, or choosing where cluster secrets live (1Password or SOPS + age).
---

# Setting up the first cluster

## Overview

Takes a machine with only Docker and DevPod to a local k3d cluster inside a
DevPod workspace, with Argo CD, Pocket ID and the apps the human picks
([apps.md](apps.md)). The human does only what needs their accounts, a browser
or sudo. You do the rest and check each step before the next.

Scope: a first-look homelab through `examples/onepassword` (1Password) or
`examples/complete` (SOPS + age). VPS and existing clusters come later.

## Rules

1. **No secret in chat, output or argv.** Never print or log a secret, and
   never ask the human to paste one into chat. Generated values go through
   pipes (`| op item create -`, `sops set --value-stdin`). The human types
   theirs into the 1Password app or the `sops` editor in their own terminal.
2. **Human-only commands go out as one copy-paste block:** anything needing
   sudo, a browser or a password. Wait for "done", then
   run the check yourself.
3. **Check before moving on.** A failed check stops the run: report where, why, and the fix.
4. **Push only to the human's repo and only the files step 6 lists.**
5. **Commands run in the workspace:** `ssh homelab.devpod 'cd /workspaces/homelab
   && bash -s' <<'EOF'` (prerequisites.md). Below they omit that wrapper.

## Steps

| # | Step | Where | Done when |
| --- | --- | --- | --- |
| 1 | Workspace, tools, Tailscale, GitHub fork | [prerequisites.md](prerequisites.md) | `ssh homelab.devpod` works and every check there passes |
| 2 | Choose the secret store and the apps | below | the human chose both |
| 3 | Store setup | path file, section "Store setup" | `AGE_RECIPIENT` is exported |
| 4 | Make the repo yours | below | the homepage Secret decrypts with your key; app toggles agree |
| 5 | Terraform inputs | path file, section "Terraform inputs"; Hermes: apps.md | no required field is missing and `Tailscale OAuth OK` |
| 6 | Commit and push | below | the configured Argo CD revision has the commit |
| 7 | Cluster and provision | below | provision succeeds; Pocket ID and every chosen app are Synced and Healthy |
| 8 | Hand over | below | the human has the URLs and the next steps |

Path file: [onepassword.md](onepassword.md) or [sops-age.md](sops-age.md).

## 2. Choose the secret store

Ask with your question tool. Offer 1Password first:

- **1Password (Recommended):** secrets stay in 1Password; the workspace holds
  only a service-account token. Needs permission to create service accounts.
- **No, I don't use 1Password.**

On "no", offer SOPS + age and get an OK: secrets are encrypted in the repo to
an age key in `~/.config/sops/age/keys.txt`, its only copy, which the human
backs up. Offer it too if 1Password fails later (no account or service account).

Then ask which apps to run: [apps.md](apps.md#ask-skillmd-step-2). The
1Password path runs the core only.

## 4. Make the repo yours

The fork carries the upstream owner's `*.enc.yaml` files and repo URL: Argo CD
would sync files your key cannot decrypt, and Pocket ID would never be Healthy.

Start each command in steps 4–6 with the path file's "key env" lines.

```bash
mise exec -- yq -i '.creation_rules[].age = strenv(AGE_RECIPIENT)' .sops.yaml
mise exec -- sops -d argocd/apps/homepage/sopssecret-homepage-auth.enc.yaml >/dev/null && echo OWN || echo FOREIGN
mise exec -- gh repo view "$(git remote get-url origin)" --json isFork -q .isFork
```

| Result | Action |
| --- | --- |
| `OWN` | Keep every `*.enc.yaml`; they are already yours. |
| `FOREIGN`; a fork, or owned by `gh api user -q .login` | Run `find argocd -name '*.enc.yaml' -delete && mise exec -- just secrets-init`. Delete **all** of them together, never one at a time: role and URI files are pairs. |
| `FOREIGN`, someone else's repo | Stop and ask the human. |

Point Argo CD at the fork: in the path's `examples/<root>/main.tf`, inside
`module "k8s"`, set `argocd_github_repo_url` to the fork's `url` (from the
`gh repo view` in prerequisites.md) plus `.git`. Edit or add the literal
argument. Never add a `variable` block (AGENTS.md). If step 6 pushes a branch
other than `master`, set `argocd_code_revision` to it the same way.

Write the app choice from step 2: [apps.md](apps.md#apply-skillmd-step-4).

Check: `secrets-init` prints `skipped 0`, and the `sops -d` above prints `OWN`.

## 6. Commit and push

Push to the branch Argo CD reads. Use `master` unless step 4 set another revision:

```bash
git add .sops.yaml argocd examples/<root>/main.tf   # SOPS: also examples/complete/{variables.tf,secrets.enc.yaml}
for f in $(git diff --cached --name-only | grep 'enc\.yaml$'); do grep -q '^sops:' "$f" || echo "NOT ENCRYPTED: $f"; done
git commit -m "chore(secrets): own age key and encrypted secrets"
git push origin HEAD:master   # replace master with the configured revision
```

Ask before pushing unless the human's prompt already allowed it. Any
`NOT ENCRYPTED` line stops the run. No push credentials: `gh auth setup-git`.

## 7. Cluster and provision

```bash
cd "$(git rev-parse --show-toplevel)"   # $PWD/kubeconfig matches only from here
mise exec -- just k3d-up                # cluster homelab-sandbox (K3D_CLUSTER_NAME overrides)
KUBECONFIG=$PWD/kubeconfig mise exec -- printenv KUBECONFIG   # $PWD/kubeconfig while .env keeps it commented
KUBECONFIG=$PWD/kubeconfig mise exec -- kubectl get nodes   # Ready
```

Then run the path's provision command (end of its path file), in the
detached (prerequisites.md): 15–30 minutes. Its `AWS_*=unused` stops the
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

- the Argo CD URL: `mise exec -- terraform -chdir=examples/<root> output -raw argocd_url`,
  and for them to run, `… output -raw argocd_admin_password`
- the app URLs: `KUBECONFIG=$PWD/kubeconfig mise exec -- kubectl get ingress -A`
  (each `https://<host>`)
- the next step: a Pocket ID passkey account, [docs/pocket-id-account.md](../../../docs/pocket-id-account.md)
- the backup reminder: the age key (`~/.config/sops/age/keys.txt` or the
  1Password item) is the only way to decrypt the cluster secrets
- teardown, only if the human asks: `devpod delete homelab` on the host removes
  the workspace with its cluster and state; its three `*-default-…` Docker
  volumes stay (`docker volume ls -f dangling=true`, remove by name, no `prune`).
  Tailscale devices, the OAuth client and the 1Password service account stay
  until the human removes them. Cluster only: `just destroy` (SOPS path) or
  `just k3d-down` plus deleting `examples/onepassword/terraform.tfstate*`.

## Common mistakes

| Symptom | Cause | Fix |
| --- | --- | --- |
| Went straight to SOPS | skipped step 2 | ask, and offer 1Password first |
| provision hangs at `argocd app wait platform-pocket-id`; SopsSecrets fail to decrypt | upstream `*.enc.yaml` kept, repo URL still upstream, or no push | steps 4 and 6 |
| Tailscale `403` / `requested tags are invalid` | missing `tagOwners` or OAuth client scopes | prerequisites.md, Tailscale |
| `Pocket ID MagicDNS not reachable` | this machine is not on the tailnet, or HTTPS certificates are off | prerequisites.md, Tailscale |
| `coder_external_auth_enabled requires …` | Coder on without a GitHub App | turn Coder off (apps.md) |
| `backstage_enabled requires argocd_github_token` | Backstage on, public repo, no PAT | turn Backstage off (apps.md) |
| an app Degraded or missing its Secret, e.g. `hermes-leader` | its Terraform literal and Argo CD row disagree | apps.md, Apply |
| `curl: (28)` loops at `Waiting for …/healthz` | Let's Encrypt `429`: certificate limit for the tailnet | `kubectl logs -n tailscale-system <ts-argocd-… pod> \| grep rateLimited`; wait for its "retry after" time, then rerun once. Never recreate the cluster |
| `Invalid index` in the `examples/onepassword` plan | a field label is missing or misspelled in the item | onepassword.md, item fields |
| no `.env`, or it still has empty values | `mise exec` runs, but every `[env]` value it sets is empty | `cp .env.example .env`, fill it |
| `devpod up` fails, `Cannot connect to the Docker daemon`, or `ssh homelab.devpod` does not resolve | Docker or the colima VM stopped, no `docker` provider, or no SSH block | prerequisites.md, Workspace |
| `command not found: terraform` or `just`, or the repo is missing | the command ran on the host | run it through `ssh homelab.devpod` (rule 5) |
| `kubectl get nodes` is empty, the node log loops on `Waiting for containerd startup` and `too many open files` | the host's inotify limit is used up by other k3d clusters and containers | the human, on the host: `sudo sysctl fs.inotify.max_user_instances=8192` (add it to `/etc/sysctl.d/` to keep it), then `k3d cluster delete <name>` in the workspace and rerun `just k3d-up` |
