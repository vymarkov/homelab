---
name: testing-app-changes
description: Use when a change to an app or platform component in k8s-homelab (argocd/**, argocd/config/features*.yaml, terraform/<app>.tf, helm/charts/**, SopsSecrets, values, Reloader annotations) needs proof before review or before calling it done; when pointing the k3d sandbox at a branch; when Docker or k3d is unavailable; or when a PR that was tested on the sandbox has been merged or its branch deleted (Argo root Unknown, ComparisonError, "unable to resolve revision").
---

# Testing app changes

## Overview

A change is **done** only when it is proven on the reused k3d sandbox, the
evidence is in the PR, and — after merge — the sandbox points back at
`master`. Static checks and CI prove the YAML renders; they do not prove
Argo syncs it, the pod rolls, or the app works.

**Violating the letter of these steps is violating the spirit.** Create one
todo per step below and tick them in order.

## Steps

1. Static checks
2. Locate the sandbox, its state checkout and its `env`
3. Record the baseline
4. Point the sandbox at your branch
5. Plan, then apply
6. Verify (common + per change type)
7. Post the evidence comment
8. After merge: point the sandbox back at `master`

## 1. Static checks

All scripts are cheap; run every one through `mise exec --` (some need `gomplate`,
`yq`, `helm` from `mise.toml`):

```bash
mise exec -- bash -c 'for s in scripts/check-*.sh scripts/test-*.sh; do bash "$s" >/dev/null 2>&1 && echo "ok   $s" || echo "FAIL $s"; done'
for p in argocd/bootstrap argocd/profiles/k3d; do mise exec -- kustomize build "$p" >/dev/null && echo "ok kustomize $p"; done
```

- `helm/charts/<c>/**` changed → also `helm lint` + `helm template`, and bump `Chart.yaml` `version`.
- `terraform/**` changed → `mise exec -- bash scripts/check-terraform-module.sh`.

## 2. Locate sandbox, state checkout, env

```bash
mise exec -- k3d cluster list                 # expect homelab-sandbox, running
# state checkout: the copy with the HIGHEST serial wins; keep ONE live copy; symlinks to it are fine
find /workspaces "$HOME" /tmp/opencode -maxdepth 7 -path '*/examples/complete/terraform.tfstate' 2>/dev/null \
  | while read f; do echo "$(jq .serial "$f") $(stat -c %y "$f" | cut -c1-16) $f"; done | sort -rn
# a DevPod workspace checkout lives inside its VM, invisible to that find — probe over the SSH alias:
ssh <ws>.devpod 'for f in $(find /workspaces -maxdepth 7 -path "*/examples/complete/terraform.tfstate" 2>/dev/null); do
  echo "$(jq .serial "$f") $(stat -c %y "$f" | cut -c1-16) $f"; done'
cd <state checkout>
eval "$(mise exec -- just k3d-env)" && kubectl get nodes    # kubeconfig is per checkout: run this HERE
mise exec -- printenv KUBECONFIG KUBE_CONFIG_PATH   # STOP unless this prints the k3d kubeconfig (mise loads .env and its values win)
kubectl -n homepage get ingress homepage -o jsonpath='{.spec.tls[0].hosts[0]}{"\n"}'
#   homepage-<ENV>  → everything after "homepage-" is the env name
export ENV=<env> TF_VAR_env=<env>
kubectl -n argocd get application root -o jsonpath='{.spec.source.targetRevision}{"\n"}'
```

- **State checkout** = the checkout whose `examples/complete/terraform.tfstate`
  provisioned this cluster (often `/workspaces/<env>/`). Run Terraform **only
  there**. A fresh worktree has no state and would try to create everything;
  an older copy (lower serial) would roll the cluster back.
- Keep ONE live checkout. If the highest serial sits in a throwaway session
  clone (e.g. `/tmp/opencode/homelab`), migrate that state into the DevPod
  workspace checkout at the next post-merge reset (step 8). Convention and
  workspace inventory:
  [docs/agents/sandbox-testing.md](../../../docs/agents/sandbox-testing.md).
- Root not on `master` and not on a deleted branch? Someone else is testing.
  Coordinate before you point it elsewhere. On a deleted branch → do step 8
  first.
- `just provision` takes `ENV`, else `DEVPOD_WORKSPACE_ID`, else `HOSTNAME`.
  A different env renames every Tailscale host → new Let's Encrypt certs
  (rate-limited). Always export the env you read from the live Ingress.
- State checkout on another branch, or with uncommitted / unpushed work? Do
  not switch it. For an `argocd/**`-only change you don't need to (step 4).
  For a Terraform change, ask the owner.

## 3. Baseline (before touching anything)

```bash
B=<scratch dir>; mkdir -p "$B"
kubectl -n argocd get applications -o custom-columns=NAME:.metadata.name,SYNC:.status.sync.status,HEALTH:.status.health.status,REV:.status.sync.revision > "$B/apps.txt"
kubectl get ingress -A -o jsonpath='{range .items[*]}{.spec.tls[*].hosts}{"\n"}{end}' | sort > "$B/hosts.txt"
# Secret / ConfigMap change: save UIDs and data hashes of the objects you will touch
kubectl -n <ns> get secret <name> -o jsonpath='{.metadata.uid} {.metadata.resourceVersion}{"\n"}' > "$B/<name>.uid"
```

Anything not Synced/Healthy in `apps.txt` is pre-existing drift: record it,
do not fix it in this PR, do not recreate anything to get rid of it.

## 4. Point the sandbox at your branch

In the **state checkout**, one gitignored override file:

```hcl
# examples/complete/argocd_code_revision_override.tf
module "k8s" {
  argocd_code_revision = "<your-branch>"
}
```

Then make **every** local override agree — Terraform merges `*_override.tf`
files in lexical order, so a forgotten one (e.g. `t3_relay_override.tf`)
silently wins and the plan shows `No changes`:

```bash
grep -n 'argocd_code_revision\|argocd_overlay_revision' examples/complete/*_override.tf examples/complete/*.auto.tfvars 2>/dev/null
# every hit must name your branch
```

- `argocd_overlay_revision` (ADR-040 overlay) is a real variable and goes in
  `*.auto.tfvars`; `argocd_code_revision` is **not** a variable of
  `examples/complete` — in `.auto.tfvars` or `-var=` it is ignored or fails.
- Terraform change too? The state checkout must also have your Terraform code
  (step 2 rule).

## 5. Plan, then apply

```bash
mise exec -- terraform -chdir=examples/complete plan -input=false -out="$B/test.plan"
```

State checkout without `mise.toml` (older `master`): `mise exec terraform@<pin> -- terraform …` with the pin from `mise.toml`.

**STOP and ask** if the plan replaces or destroys any Ingress, Namespace or
`ts-*` proxy, or changes a hostname / `tsSuffix`. For an Argo-only change
expect exactly `1 to change` (`kubernetes_manifest.argocd_root`).

```bash
mise exec -- terraform -chdir=examples/complete apply -input=false "$B/test.plan"
kubectl -n argocd annotate application root argocd.argoproj.io/refresh=hard --overwrite
kubectl -n argocd wait application/root --for=jsonpath='{.status.sync.status}'=Synced --timeout=300s
```

`just provision` runs `apply -auto-approve`; use it only after the plan above
looked right with the same `ENV`.

## 6. Verify

Common to every change:

| Check | How |
|---|---|
| App on your commit | `git rev-parse origin/<branch>` appears in `.status.sync.revision` (directory apps) or `.status.sync.revisions[]` (multi-source helm apps; `revision` is empty there); Synced/Healthy |
| Rollout | `kubectl -n <ns> rollout status deploy/<name>` (get names with `kubectl get deploy -l app.kubernetes.io/instance=<app>`) |
| New behaviour | Smoke through `kubectl port-forward` (no cert cost): HTTP/API call that exercises the change, not just `/` |
| Nothing else moved | hosts list == `$B/hosts.txt`; apps list diff vs `$B/apps.txt` only shows your app |

Per change type:

| You changed | Also prove |
|---|---|
| values / resources / env | Live object carries the new value (`kubectl get deploy … -o jsonpath`) |
| Secret (SopsSecret, URI) | Secret **UID == baseline** (updated in place); data hash == `sops -d` value; workload **metadata** has `secret.reloader.stakater.com/reload` listing it; `last-reloaded-from` names it; pod start > Secret update; app really uses the new value (e.g. DB sessions from the pod IP on the new DB, none on the old) |
| ConfigMap | Same as Secret with `configmap.reloader.stakater.com/reload`; `subPath` mounts never update without a roll |
| OIDC / login | UI login per `docs/testing/ui-checks.md` (Mailpit OTP) |
| Ingress host / TLS | Ask first — every new host costs a certificate (`docs/agents/tailscale-certificates.md`) |
| Terraform Tailscale Ingress for an Argo workload | The operator makes the `ts-*` proxy and requests the certificate only once the backend Service exists; until then the Ingress shows `InvalidIngressBackend` / `NoValidBackends`. Prove proxy pod, certificate and URL together with the workload |

## 7. Evidence comment (required shape)

Post as a PR comment; never include secrets, URIs with credentials, OTPs or keys.

```markdown
## Live k3d verification
**Cluster:** k3d `homelab-sandbox`, env `<env>`, reused (not recreated). Argo root → `<branch>` @ `<sha>`.
**Plan:** `<a> to add, <c> to change, <d> to destroy`; Ingress/Namespace/ts-* untouched: <yes/no>.

| Check | Command (short) | Result |
|---|---|---|
| … | … | … |

**Pre-existing drift (in baseline, unrelated):** <app: state> …
**Not verified:** <check> — <reason>; waived by owner: <link or "no">
```

## 8. After merge (always, even in a later session)

The branch is deleted on merge; a root still pointing at it goes
`Unknown` and stops reconciling every app.

State checkout without `mise.toml` (older `master`): `mise exec terraform@<pin> -- terraform …` with the pin from `mise.toml`.

```bash
# in the state checkout: every override from step 4 → master
sed -i 's/"<your-branch>"/"master"/' examples/complete/*_override.tf examples/complete/*.auto.tfvars
export ENV=<env> TF_VAR_env=<env>
mise exec -- terraform -chdir=examples/complete plan -input=false -out="$B/reset.plan"   # expect only root revisions
mise exec -- terraform -chdir=examples/complete apply -input=false "$B/reset.plan"
kubectl -n argocd get application root -o jsonpath='{.spec.source.targetRevision} {.status.sync.status}/{.status.health.status}{"\n"}'  # master Synced/Healthy
```

Found the sandbox on a deleted branch that is not yours? Same steps; report
what you reset.

## Isolated, disposable k3d test

Some end-to-end checks need a fresh cluster, for example `examples/minimal`,
which owns local Terraform state and has no resources in the reused
`homelab-sandbox`. Use this path only when the task or owner explicitly calls
for a separate disposable cluster. Give it a unique name and kubeconfig; do
not point it at `homelab-sandbox`, another shared cluster, or production.

Argo CD must use the repository's configured remote and a test revision
available from that remote. Do not add an in-cluster Git server to make a
local checkout reachable. If the test revision is not available remotely,
report that as a blocker instead of adding test-only Git infrastructure.

After collecting verification evidence, clean up in this order:

1. Destroy Terraform-managed resources using that test's own state and
   kubeconfig.
2. Remove any test-only resources and the disposable cluster.
3. Delete its kubeconfig, local state, plans, and scratch files.
4. Revert test-only source/configuration changes, keeping the intended change
   under test.

Report any cleanup step that failed; do not claim the test is complete until
the test-only resources and edits are gone.

## Docker or k3d unavailable

Try `bash .cursor/start-docker.sh` (idempotent; see `docs/agents/environment.md`).
Still down → report **NOT done**, list the pending checks from step 6, leave
the PR not-ready. Never "done, with a footnote".

## Red flags — STOP

| Thought | Reality |
|---|---|
| "CI and `helm template` are green; it's a one-line values change" | Renders ≠ syncs ≠ works. Step 6. |
| "Report done, note that k3d was skipped" | A footnote is a silent skip. Report NOT done. |
| "CI's cluster job counts as the live check" | It does not run your app on the sandbox. |
| "Recreate k3d for a clean baseline" / "delete the Ingress to fix TLS" / "toggle the app off and on" | Burns rate-limited certs for every host. Record drift instead. |
| "Turn off auto-sync on the app, then scale it to 0" | The ApplicationSet restores the sync policy and self-heal the replicas. Pause the controller ([argocd.md](../../../docs/agents/argocd.md), "Holding an app still"). |
| "`kubectl patch` root is fastest" | Adds a `kubectl-patch` field manager; next provision fails. Use the override file. |
| "Put `argocd_code_revision` in `.auto.tfvars`" | Not a variable of `examples/complete`; silently ignored. |
| "Run `just provision` from my fresh worktree" | No state there. Use the state checkout. |
| "PR merged, we're done" / "cleanup was someone else's session" | Step 8. A deleted branch breaks root for everyone. |
