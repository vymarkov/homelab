---
name: rebuilding-sandbox
description: Use when a homelab DevPod sandbox (homelab-sandbox-*) is rebuilt from zero — `devpod delete` / `devpod up` of a sandbox, a recreated workspace missing `examples/complete/secrets/age.key` or `secrets.enc.yaml`, or a fresh `just provision` stuck on `<app>-<env>-1` Tailscale names, Let's Encrypt `429` or a GHCR `Error locating chart`.
---

# Rebuilding a sandbox

## Overview

A rebuild takes a `homelab-sandbox-*` DevPod workspace to a new checkout of
`vymarkov/homelab@master`, a new k3d cluster and a `just provision` that ends
with every Argo CD app `Synced` and `Healthy`.

It is the expensive path: the default is to reuse the running cluster
([testing-app-changes](../testing-app-changes/SKILL.md)). Rebuild only when
the owner asks or the workspace is gone. A first cluster with the human's own
repo and key is [setup-cluster](../setup-cluster/SKILL.md).

## Rules

1. **Owner's go first.** One rebuild spends about 10 Let's Encrypt
   certificates and 10 ACME account registrations
   ([tailscale-certificates.md](../../../docs/agents/tailscale-certificates.md)).
2. **One rebuild at a time per host, hours apart**: new ACME registrations run
   out before certificates
   ([why](../../../docs/agents/tailscale-certificates.md#rebuilt-sandbox-stale-names-and-registrations)).
3. **No secret in output or argv.** The key and `.env` are only piped and
   copied; checks print `DECRYPTS`, counts or hashes.
4. **Run `just provision` once per cause.** Fix what failed, then rerun; the
   environment name stays the same.

## Where the sandbox secrets live

The public repo ships the dummy `examples/complete/secrets/*.enc.yaml`
(ADR-034 exception). Their key and the Terraform inputs are gitignored and live
**only inside the sandboxes**, as the files themselves
(`examples/complete/secrets/age.key`, `examples/complete/secrets.enc.yaml`),
as `.env` lines (mode `600`, loaded by mise `_.file`), or both:

| Variable | Holds | Becomes |
| --- | --- | --- |
| `SOPS_AGE_KEY` | the dummy age key (`age1v5z7…`) | `examples/complete/secrets/age.key` (`main.tf` reads the file) |
| `K3D_SECRETS_ENC_YAML_B64` | base64 of `examples/complete/secrets.enc.yaml`, encrypted to that key; holds the real Tailscale OAuth client; **not in Git** (gitignored `*.enc.yaml`) | `examples/complete/secrets.enc.yaml` |

`devpod delete` wipes the files and `.env`, so step 1 saves both. Every
sandbox carries the same pair: a lost one is restored from any running
`homelab-sandbox-*`.

After `sops examples/complete/secrets.enc.yaml` in a sandbox that also keeps
the `.env` line, rewrite it in the same session so the two forms agree:

```bash
b=$(base64 -w0 examples/complete/secrets.enc.yaml)
sed -i "s|^K3D_SECRETS_ENC_YAML_B64=.*|K3D_SECRETS_ENC_YAML_B64=$b|" .env
```

## Steps

`ws` is the workspace id. Host commands run on the machine that runs
`devpod`; workspace commands run as
`ssh "$ws.devpod" "cd /workspaces/$ws && …"` (`mise exec --`, never `bash -lc`;
[sandbox-testing.md](../../../docs/agents/sandbox-testing.md)).

| # | Step | Done when |
| --- | --- | --- |
| 1 | Save | the backup holds the key, as `age.key` or a `SOPS_AGE_KEY=` line |
| 2 | Recreate | the checkout is on `master` |
| 3 | Restore secrets | `DECRYPTS` and `0` placeholders |
| 4 | Free the tailnet names | `tailnet clean for <ws>` |
| 5 | Cluster | node `Ready` |
| 6 | Provision | `PROVISION_EXIT=0` |
| 7 | Verify | every app `Synced`/`Healthy` except the known ones |
| 8 | Hand back | lease state and the report |

### 1. Save (host)

Check the lease and the unpushed work with the `using-devpod` agent skill.
Copy uncommitted diffs, stashes and untracked files the human wants to keep,
then the secrets in both forms:

```bash
b=~/.devpod/backups/$ws-$(date +%F); mkdir -p "$b"; chmod 700 "$b"; umask 077
for f in .env examples/complete/secrets/age.key examples/complete/secrets.enc.yaml; do
  ssh "$ws.devpod" "test -f /workspaces/$ws/$f" && ssh "$ws.devpod" "cat /workspaces/$ws/$f" > "$b/${f##*/}"
done
{ [ -s "$b/age.key" ] || grep -q '^SOPS_AGE_KEY=' "$b/.env"; } && echo KEY_SAVED
```

No `KEY_SAVED`: take the same files from another running sandbox
(`ssh homelab-sandbox-<n>.devpod "cat /workspaces/homelab-sandbox-<n>/<file>"`).

### 2. Recreate (host)

Keep the provider from `devpod list` (`docker`, `proxmox-pool`, …).
`<repo-url>` is the Forgejo URL of the repo (the `origin` of a host clone),
not the GitHub mirror. Older sandboxes still have the GitHub URL as `origin`,
so do not read it from the workspace. The host clones it, so `git ls-remote
<repo-url> HEAD` must work there without a prompt; if it asks for a username,
add a git credential helper for the Forgejo host first.

```bash
devpod delete "$ws" --force
devpod up <repo-url>@master --id "$ws" --provider <provider> --ide none
ssh "$ws.devpod" "git -C /workspaces/$ws log -1 --oneline"   # master head
```

### 3. Restore secrets

Saved files go back first; the `.env` lines fill only what is still missing:

```bash
ssh "$ws.devpod" "umask 077; cat > /workspaces/$ws/.env" < "$b/.env"
for f in secrets/age.key secrets.enc.yaml; do
  [ -s "$b/${f##*/}" ] && ssh "$ws.devpod" "umask 077; cat > /workspaces/$ws/examples/complete/$f" < "$b/${f##*/}"
done
ssh "$ws.devpod" "cd /workspaces/$ws && umask 077 && mise exec -- bash -c '
  cd examples/complete
  [ -s secrets/age.key ] || printf \"%s\n\" \"\$SOPS_AGE_KEY\" > secrets/age.key
  [ -s secrets.enc.yaml ] || printf \"%s\" \"\$K3D_SECRETS_ENC_YAML_B64\" | base64 -d > secrets.enc.yaml
  sops -d secrets.enc.yaml >/dev/null && echo DECRYPTS
  sops -d secrets.enc.yaml | grep -c CHANGE_ME'"
```

Existing files stay as they are: the key file feeds the operator Secrets, so
rewriting it on a live cluster shows up as a Terraform diff.

### 4. Free the tailnet names (workspace)

The old cluster's proxies stay on the tailnet as offline `<app>-<ws>` devices.
New proxies then come up as `<app>-<ws>-1`, and provision waits on
`https://argocd-<ws>…/healthz` forever. Print the plan, read it, then apply:

```bash
mise exec -- sops -d examples/complete/secrets.enc.yaml \
  | mise exec -- yq -r '[.tailscale.oauth_client_id, .tailscale.oauth_client_secret] | .[]' \
  | mise exec -- go -C .agents/skills/rebuilding-sandbox/prune-tailnet run . "$ws"   # then add --apply
```

[`prune-tailnet`](prune-tailnet/main.go) (Go, standard library only) deletes
offline `<app>-<ws>[-N]` devices and renames online `<app>-<ws>-N` back to
`<app>-<ws>`, so it also repairs a provision that already got `-1` names. It
only matches names ending in `-<ws>` or `-<ws>-N`; the plan lists every device
it will touch.

### 5. Cluster (workspace)

```bash
mise exec -- just k3d-up
KUBECONFIG=$PWD/kubeconfig mise exec -- kubectl get nodes   # Ready
```

### 6. Provision (workspace, detached, 15–30 min)

```bash
mkdir -p /tmp/empty-docker && echo '{}' > /tmp/empty-docker/config.json
setsid nohup bash -c 'export DOCKER_CONFIG=/tmp/empty-docker AWS_ACCESS_KEY_ID=unused AWS_SECRET_ACCESS_KEY=unused AWS_EC2_METADATA_DISABLED=true
  mise exec -- just provision; echo PROVISION_EXIT=$?' </dev/null >/tmp/provision.log 2>&1 &
```

- `DOCKER_CONFIG`: the DevPod credential helper hands Terraform's Helm client
  a GHCR token that breaks the public OCI charts (Common failures).
- `AWS_*`: [setup-cluster step 7](../setup-cluster/SKILL.md#7-cluster-and-provision).
- The environment name comes from `DEVPOD_WORKSPACE_ID`, so the hosts are
  `<app>-<ws>`. Change Terraform only through `just provision`; a direct
  `terraform apply` falls back to `sandbox`.

### 7. Verify (workspace)

```bash
KUBECONFIG=$PWD/kubeconfig mise exec -- argocd app list --core
curl -fsS -o /dev/null -w '%{http_code}\n' "$(mise exec -- terraform -chdir=examples/complete output -raw argocd_url)/healthz"   # 200
```

Known on `master` (2026-12-21), not a rebuild failure:

- `app-onetimesecret` `OutOfSync`/`Healthy`: only the valkey StatefulSet
  differs.
- `platform-coder` `OutOfSync` until the `coder-workspaces` namespace exists;
  `argocd app sync platform-coder --core` once.

### 8. Hand back

Release or claim the lease (`using-devpod` agent skill) and report: workspace,
commit, app table, Argo CD URL, and anything skipped.

## Common failures

| Symptom | Cause | Fix |
| --- | --- | --- |
| loops at `Waiting for https://argocd-<ws>…/healthz`; `tailscale status` shows `argocd-<ws>-1` | stale devices from the old cluster | step 4 with `--apply`; provision continues by itself |
| `curl: (28)` loops; `ts-*` logs show `rateLimited` or `429 too many new registrations` | Let's Encrypt limit | wait for the logged "retry after", then probe once ([tailscale-certificates.md](../../../docs/agents/tailscale-certificates.md)) |
| `Error locating chart oci://ghcr.io/…: unexpected end of JSON input` | DevPod `credsStore` in `~/.docker/config.json` | `DOCKER_CONFIG` as in step 6, rerun |
| outputs and hosts say `-sandbox` instead of `-<ws>` | Terraform run outside `just provision` | rerun `just provision` |
| `no identity matched any of the recipients`; Pocket ID never Healthy | neither `age.key` nor the `.env` line was restored | step 3 |
