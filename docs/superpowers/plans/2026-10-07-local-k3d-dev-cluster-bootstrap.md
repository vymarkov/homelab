# Local k3d Dev Cluster Bootstrap Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Stand up a disposable local Kubernetes cluster (`k3d`) and converge
it to the same platform state as production — Tailscale operator, Argo CD,
the SOPS secrets operator, the GitOps root Application, and (optionally)
Coder / Pocket ID OIDC clients — by driving `terraform-dev/` through the
three bootstrap steps documented in `docs/terraform-dev-bootstrap.md`.

**Architecture:** `terraform-dev/` is a thin wrapper (`module "k8s" { source =
"../terraform" }`) with its own **local** Terraform state, so it can target
the disposable `k3d` cluster without touching the production or DR Neon `pg`
backends. Because `hashicorp/kubernetes`'s `kubernetes_manifest` resolves a
CRD's kind at **plan** time, the bootstrap is staged into three `-var-file`
layers (`step1.tfvars` → `step2.tfvars` → `step3.tfvars`) so CRD-backed
resources (`Application`, `DNSConfig`) are only turned on after the Helm
releases that install those CRDs have already applied.

**Tech Stack:** `devbox` (pinned `terraform@1.15.0`, `kubectl@1.33.3`,
`kubernetes-helm@3.19.1`, `k3d@5.9.0`, `argocd@3.1.9`, `sops@3.11.0`,
`age@1.3.1`), Docker (k3d runs k3s-in-Docker), `just` (k3d recipes).

## Adaptation note (infra bootstrap, not a code feature)

This plan drives an **existing, already-implemented** Terraform module
against a throwaway cluster — it does not add source code. There is no
"write a failing test, then implement" cycle, so each task's **Step 2** below
runs a **verification command** (plan diff, `kubectl get`, `argocd app get`,
HTTP check) in place of a unit test, with the exact command and the exact
expected output/exit code. Nothing produced by executing this plan is
git-trackable — `terraform-dev/terraform.tfvars`, `terraform-dev/*.tfstate*`,
and the generated `kubeconfig` are all gitignored (`.gitignore:9,14-19,53` /
root `kubeconfig` entry) — so tasks end with a **Checkpoint** step (record
the verified state) instead of `git add && git commit`. The only
git-trackable artifact in this whole flow is this plan document itself.

## Global Constraints

- Always run `terraform`/`kubectl`/`helm`/`k3d`/`argocd` through
  `devbox run --` (or inside `devbox shell`) — bare-shell invocations use
  unpinned tool versions and cause drift (AGENTS.md, CLAUDE.md).
- Local Kubernetes is **k3d only** (`just k3d-up`). Never use `kind`.
- `terraform-dev/` uses a **local** backend (`terraform-dev/backend.tf` →
  `terraform.tfstate`). Never point `terraform/` or `terraform-dr/`
  (Neon `pg` backend) at the `k3d` cluster.
- Keep `longhorn_enabled = false` on `k3d` — Docker has no iSCSI, which
  Longhorn requires (`docs/k3d-dev-cluster.md`).
- The Helm and Kubernetes Terraform providers read `KUBE_CONFIG_PATH`, **not**
  the standard `KUBECONFIG`. Export both every shell session
  (`eval "$(just k3d-env)"` does this for you).
- `argocd_root_app_enabled` and `tailscale_dnsconfig_enabled` default `true`
  in `terraform-dev/variables.tf`, but a **greenfield** plan with either one
  still `true` fails with `no matches for kind` — `kubernetes_manifest`
  resolves the CRD kind at plan time, before `helm_release.argocd` /
  `helm_release.tailscale_operator` have installed it. `step1.tfvars` forces
  both `false`; only flip them on via `step2.tfvars` after step 1 is applied.
- `pocketid_api_token` must be a string of **at least 16 characters**
  whenever `argocd_enabled = true`, even while `pocketid_oidc_enabled` stays
  `false` (`terraform/variables.tf:424-427`, enforced by a `validation`
  block — plan fails otherwise).
- `argocd_dex_github_enabled = true` requires non-empty
  `argocd_dex_github_client_id`, `argocd_dex_github_client_secret`, and at
  least one `argocd_dex_github_admins` entry (`terraform/argocd.tf:170-179`,
  a `lifecycle.precondition`, ADR-004). `step1.tfvars` sets this flag `true`
  unconditionally, so a sandbox run with no real GitHub OAuth App must
  override it back to `false` with `-var` (highest precedence, wins over
  `-var-file`).
- Never commit `terraform-dev/terraform.tfvars`, `terraform-dev/*.tfstate*`,
  `.terraform/`, or the generated `kubeconfig` — all gitignored by design
  (secrets + machine-local state).
- Tear down in **reverse** order: `terraform -chdir=terraform-dev destroy`
  before `just k3d-down`.
- `-var-file` flags stack left to right; a later file wins on a shared key
  (`step1.tfvars` → `step2.tfvars` → `step3.tfvars`).

---

### Task 1: Verify the toolchain and Docker daemon are ready

**Reads:** `devbox.json`, `.cursor/start-docker.sh` (Cloud Agent only)
**Writes:** none

**Produces:** a confirmed-working `devbox` shell with Docker reachable, for
every later task in this plan to build on.
**Consumes:** nothing from a prior task (first task).

- [ ] **Step 1: Confirm whether a devbox shell is already active**

```bash
echo "${DEVBOX_SHELL_ENABLED:-<unset>}"
```

Expected: prints `1` if you're already inside `devbox shell` (then drop the
`devbox run --` prefix in every command below); prints `<unset>` otherwise
(then keep every `devbox run --` prefix as written in this plan).

- [ ] **Step 2: Verify the Docker daemon is reachable**

```bash
devbox run -- docker info >/dev/null && echo DOCKER_OK
```

Expected: prints `DOCKER_OK`. If this fails on the Cloud Agent image, run
`bash .cursor/start-docker.sh` first (starts `dockerd` with `setsid --fork`,
no systemd) and retry. On a DevContainer, `wait-for-docker.sh` already
blocked container startup until this succeeded, so a failure there usually
means the host Docker socket is not mounted.

- [ ] **Step 3: Verify the pinned CLI versions resolve**

```bash
devbox run -- k3d version
devbox run -- kubectl version --client
devbox run -- terraform version
devbox run -- argocd version --client
```

Expected: each prints a version line with no "command not found" error.
Exact pinned versions live in `devbox.json` (`k3d@5.9.0`,
`kubectl@1.33.3`, `terraform@1.15.0`, `argocd@3.1.9`) — don't worry if the
printed version string has a different patch suffix than the pin; worry only
if the command is missing.

- [ ] **Checkpoint**

No files changed. Note in your working log: "Docker + devbox toolchain
verified" before moving to Task 2.

---

### Task 2: Create the local k3d cluster and point the shell at it

**Reads:** `justfile` (`k3d-up`, `k3d-env`, `k3d-status` recipes)
**Writes:** `./kubeconfig` (gitignored, mode `600`), a `k3d`-managed Docker
network and containers named after the `homelab-sandbox` cluster (or
`$K3D_CLUSTER_NAME` if overridden)

**Produces:** a reachable Kubernetes API at the path recorded in
`./kubeconfig`, and `KUBECONFIG`/`KUBE_CONFIG_PATH` exported in the current
shell.
**Consumes:** Task 1's working Docker daemon.

- [ ] **Step 1: Create the cluster**

```bash
devbox run -- just k3d-up
```

Expected: exits `0`. Internally this runs
`k3d cluster create homelab-sandbox --kubeconfig-update-default=false --kubeconfig-switch-context=false --wait`,
then writes `./kubeconfig` via `k3d kubeconfig get` and `chmod 600` it
(`justfile:32-45`). `--kubeconfig-update-default=false` means this does
**not** touch `~/.kube/config` — only the local `./kubeconfig` file is
written.

- [ ] **Step 2: Point the shell at the new cluster and verify the API**

```bash
eval "$(devbox run -- just k3d-env)"
devbox run -- kubectl get nodes
```

Expected: `k3d-env` prints two `export` lines
(`KUBECONFIG=.../kubeconfig`, `KUBE_CONFIG_PATH=.../kubeconfig`); after
`eval`, `kubectl get nodes` lists at least one node (`k3d-homelab-sandbox-server-0`
by default) with `STATUS` `Ready`. A non-`Ready` status or an empty list
means the cluster isn't finished bootstrapping — re-run
`devbox run -- just k3d-status` and wait before continuing.

- [ ] **Checkpoint**

No git-trackable files changed (`./kubeconfig` is gitignored by the root
`kubeconfig` entry). Keep this shell session open — `KUBE_CONFIG_PATH` must
stay exported for every `terraform-dev` command in the rest of this plan. If
you open a new shell, re-run Step 2's `eval` line before continuing.

---

### Task 3: Prepare terraform-dev inputs and initialize the working directory

**Reads:** `terraform-dev/terraform.tfvars.example`, `terraform-dev/variables.tf`
**Writes:** `terraform-dev/terraform.tfvars` (new, gitignored),
`terraform-dev/.terraform/` (new, gitignored), `.env` additions (gitignored)

**Produces:** a `terraform.tfvars` file that plans cleanly against `k3d`
(dummy values for every provider that is configured unconditionally, plus
the one real local secret this bootstrap needs: `pocketid_api_token`), and
an initialized `terraform-dev/` working directory.
**Consumes:** Task 2's exported `KUBE_CONFIG_PATH`.

- [ ] **Step 1: Copy the example tfvars**

```bash
cp terraform-dev/terraform.tfvars.example terraform-dev/terraform.tfvars
```

Expected: `terraform-dev/terraform.tfvars` now exists and is **not** tracked
by git (`git status --short terraform-dev/` must show nothing, because
`*.tfvars` is gitignored except the three `step*.tfvars` files). The example
already sets safe dummy values for every provider that must be configured
even when its resources are disabled (Cloudflare, Tailscale OAuth, S3
backup credentials for Longhorn/PostgreSQL/Argo CD) and disables Longhorn,
CloudNativePG, Plex/Transmission/Linkding, and `sops_secrets_operator_enabled`
(flipped on later via `step1.tfvars`).

- [ ] **Step 2: Generate the Pocket ID static API token**

```bash
echo "TF_VAR_pocketid_api_token=$(uuidgen)" >> .env
```

Expected: `.env` gains one line, e.g.
`TF_VAR_pocketid_api_token=3f29b9a0-...`. This is required because
`var.pocketid_api_token` has a `validation` block in `terraform/variables.tf:424-427`
that fails the plan whenever `argocd_enabled = true` (set in `step1.tfvars`,
Task 4) and the token is shorter than 16 characters — the tfvars example
leaves it at its empty default. `devbox.json` sets `"env_from": ".env"`, so
every `devbox run --` picks this up automatically; no manual `export` or
shell restart needed. This is intentionally **not** a `SopsSecret` (ADR-005
exception documented in ADR-006) — it is an operator-generated UUID, not a
long-lived credential.

- [ ] **Step 3: Initialize the working directory**

```bash
devbox run -- terraform -chdir=terraform-dev init
```

Expected: exits `0`, ending with `Terraform has been successfully
initialized!`. This downloads providers into `terraform-dev/.terraform/`
(gitignored) and locks them against the existing
`terraform-dev/.terraform.lock.hcl` (already committed — do not delete it).

- [ ] **Checkpoint**

No git-trackable files changed (`.env` and `terraform-dev/terraform.tfvars`
are both gitignored). Run `git status --short` and confirm it reports
nothing under `terraform-dev/` or `.env` before moving on.

---

### Task 4: Apply Step 1 — platform Helm releases, no CRD-backed manifests

**Reads:** `terraform-dev/step1.tfvars`
**Writes:** Kubernetes objects in the `k3d` cluster: namespaces + Helm
releases for the Tailscale operator, Argo CD, and the SOPS secrets operator;
`terraform-dev/terraform.tfstate` (local, gitignored)

**Produces:** a running Argo CD instance (admin password available via
Terraform output) and the `applications.argoproj.io` CRD, which Task 6
depends on.
**Consumes:** Task 3's initialized working directory and `terraform.tfvars`.

- [ ] **Step 1: Plan step 1, with the Dex GitHub SSO flag forced off**

```bash
devbox run -- terraform -chdir=terraform-dev plan \
  -var-file=step1.tfvars \
  -var="argocd_dex_github_enabled=false"
```

Expected: exits `0` and ends with a plan summary (`Plan: N to add, 0 to
change, 0 to destroy`). The `-var` override is required here: `step1.tfvars`
sets `argocd_dex_github_enabled = true` (`terraform-dev/step1.tfvars:13`),
but `terraform.tfvars.example` leaves `argocd_dex_github_client_id` /
`_client_secret` / `_admins` empty, which trips the `lifecycle.precondition`
in `terraform/argocd.tf:170-179` ("When argocd_dex_github_enabled is true,
set argocd_dex_github_client_id, ... (ADR-004)."). `-var` has the highest
precedence, so it wins over the `true` set by `-var-file=step1.tfvars`. If
you *do* want to exercise GitHub SSO locally, skip this override and instead
create a real GitHub OAuth App (callback
`https://argocd-sandbox.<tailnet>.ts.net/api/dex/callback`) and put its
client ID/secret plus your GitHub username into `terraform-dev/terraform.tfvars`
(`argocd_dex_github_client_id`, `argocd_dex_github_client_secret`,
`argocd_dex_github_admins = ["<your-github-username>"]`) before planning.

- [ ] **Step 2: Apply step 1**

```bash
devbox run -- terraform -chdir=terraform-dev apply \
  -var-file=step1.tfvars \
  -var="argocd_dex_github_enabled=false"
```

Expected: exits `0`, ending with `Apply complete! Resources: N added, 0
changed, 0 destroyed.` Confirm with `yes` at the interactive prompt (or add
`-auto-approve` once you trust the plan).

- [ ] **Step 3: Verify the platform pods are healthy**

```bash
devbox run -- kubectl -n argocd get pods
devbox run -- kubectl get crd applications.argoproj.io
devbox run -- kubectl -n tailscale get pods
devbox run -- kubectl -n sops get pods
```

Expected: every pod in `argocd`, `tailscale`, and `sops` namespaces reaches
`STATUS` `Running` (allow a minute for image pulls on first run); the
`applications.argoproj.io` CRD exists (second command prints its name and
age instead of a "not found" error) — Task 6 needs exactly this CRD present.

- [ ] **Checkpoint**

Fetch and record the Argo CD admin password for your own reference (do not
paste it into a committed file):

```bash
devbox run -- terraform -chdir=terraform-dev output -raw argocd_admin_password
```

No git-trackable files changed. `terraform-dev/terraform.tfstate*` is
gitignored by `.gitignore:17-18`.

---

### Task 5: Verify Argo CD is reachable and log in with the CLI

**Reads:** none new
**Writes:** local `argocd` CLI config (`~/.config/argocd/config`, outside
the repo)

**Produces:** a confirmed, authenticated Argo CD CLI session — proves the
Tailscale Ingress + Argo CD server chain from Task 4 actually serves
traffic, not just that the pods are `Running`.
**Consumes:** Task 4's running Argo CD release and its `argocd_admin_password`
output.

- [ ] **Step 1: Determine the sandbox host**

The `env` variable defaults to `sandbox` in `terraform-dev/variables.tf:28-32`,
so the Argo CD UI/API host is `argocd-sandbox.<tailnet>.ts.net`, where
`<tailnet>` is your `tailnet_network_name` tfvar (empty by default in the
example — if you left it empty, Tailscale Ingress hostnames won't resolve
over MagicDNS yet; see Step 2's fallback).

- [ ] **Step 2: Log in**

With a real tailnet name configured and Tailscale Ingress reachable:

```bash
devbox run -- argocd login argocd-sandbox.<tailnet>.ts.net \
  --grpc-web --username admin
```

Expected: prompts for a password (paste the value from Task 4's
Checkpoint), then prints `'admin:login' logged in successfully` and
`Context 'argocd-sandbox.<tailnet>.ts.net' updated`. Use `--grpc-web`
always — the CLI talks through the Tailscale Ingress, which terminates TLS
and does not pass native gRPC; never use `--plaintext`.

Fallback (no Tailscale Ingress / no tailnet configured yet, pure in-cluster
smoke test): port-forward directly to the Argo CD server Service instead:

```bash
devbox run -- kubectl -n argocd port-forward svc/argocd-server 8080:443 &
devbox run -- argocd login localhost:8080 --grpc-web --insecure --username admin
kill %1
```

- [ ] **Step 3: Confirm the session**

```bash
devbox run -- argocd account get-user-info
```

Expected: prints `Logged In: true` and `Username: admin`.

- [ ] **Checkpoint**

No git-trackable files changed. Note "Argo CD CLI login verified" and move
to Task 6.

---

### Task 6: Apply Step 2 — root Application and Tailscale DNSConfig

**Reads:** `terraform-dev/step2.tfvars`, `argocd/root-app.yaml`
**Writes:** Kubernetes objects in the `k3d` cluster: an `Application`
(`argoproj.io`) CR for the GitOps root app, a `DNSConfig` (`tailscale.com`)
CR, Helm release upgrade for Coder's namespace/ConfigMap/Ingress scaffolding;
`terraform-dev/terraform.tfstate` (updated)

**Produces:** a syncing root Application that fans out into the
`argocd/bootstrap/` ApplicationSet, which in turn creates child Applications
per `argocd/config/features.yaml`.
**Consumes:** Task 4's `applications.argoproj.io` CRD and running Tailscale
operator (for the `dnsconfigs.tailscale.com` CRD).

- [ ] **Step 1: Plan step 2 on top of step 1**

```bash
devbox run -- terraform -chdir=terraform-dev plan \
  -var-file=step1.tfvars -var-file=step2.tfvars \
  -var="argocd_dex_github_enabled=false"
```

Expected: exits `0` with a plan summary. If this instead fails with `no
matches for kind "Application" in version "argoproj.io/v1alpha1"` or the
`DNSConfig` equivalent, Task 4's apply did not finish installing the
corresponding Helm release yet — re-run Task 4 Step 3's verification
commands and wait for `Running` pods before retrying.

- [ ] **Step 2: Apply step 2**

```bash
devbox run -- terraform -chdir=terraform-dev apply \
  -var-file=step1.tfvars -var-file=step2.tfvars \
  -var="argocd_dex_github_enabled=false"
```

Expected: exits `0`, `Apply complete!` with resources added for the
`Application` and `DNSConfig` manifests (and Coder's namespace scaffolding,
since `step2.tfvars` also flips `coder_enabled = true`).

- [ ] **Step 3: Verify GitOps convergence**

```bash
devbox run -- kubectl -n argocd get application root-app
devbox run -- kubectl -n argocd get applicationset
devbox run -- kubectl -n argocd get applications
```

Expected: `root-app` reaches `SYNC STATUS` `Synced` and `HEALTH STATUS`
`Healthy` (allow a minute for the initial Git clone + sync — the repo
`argocd_github_repo_url` defaults to the public
`https://github.com/vymarkov/k8s-homelab.git`, so no token is required for a
read-only clone); the `ApplicationSet` from `argocd/bootstrap/` exists; the
third command lists one child `Application` per entry enabled in
`argocd/config/features.yaml`. Child apps for day-2 workloads that need
secrets not seeded in this bootstrap (e.g. `platform-cnpg-cluster`,
`platform-pocket-id`) may stay `OutOfSync` or `Progressing` — that's expected
and out of scope for this plan; see ADR-005 / `docs/sops-age-key-bootstrap.md`
to feed in a real age key if you want those to converge too.

- [ ] **Checkpoint**

No git-trackable files changed. Note "root Application Synced/Healthy,
ApplicationSet producing child apps" and move to Task 7.

---

### Task 7: (Optional) Apply Step 3 — Coder and Pocket ID OIDC clients

**Reads:** `terraform-dev/step3.tfvars`
**Writes:** Kubernetes objects (Coder external-auth Secret/ConfigMap
updates); Pocket ID OIDC client objects via the `pocketid` Terraform provider

**Produces:** Coder's GitHub external-auth wiring and (if you completed the
Pocket ID `/setup` flow) OIDC client registrations for Coder/Immich.
**Consumes:** Task 6's Healthy root Application (so `platform-coder` and
`platform-pocket-id` child Applications exist), plus a Pocket ID admin
account created manually per `docs/pocket-id-account.md`.

Skip this task entirely if you only need the platform + GitOps bootstrap
(Tasks 1–6) and don't need Coder or Pocket ID OIDC clients locally.

- [ ] **Step 1: Confirm the prerequisite is met**

```bash
devbox run -- kubectl -n argocd get application platform-pocket-id \
  -o jsonpath='{.status.health.status}{"\n"}'
```

Expected: prints `Healthy`. If it instead prints `Progressing`, `Degraded`,
or the command errors (Application not found yet), wait and retry — Step 3's
`pocketid_oidc_enabled = true` plans against the live Pocket ID API via the
`pocketid` Terraform provider, which fails outright if that API isn't up.

- [ ] **Step 2: Plan step 3 on top of steps 1 and 2**

```bash
devbox run -- terraform -chdir=terraform-dev plan \
  -var-file=step1.tfvars -var-file=step2.tfvars -var-file=step3.tfvars \
  -var="argocd_dex_github_enabled=false"
```

Expected: exits `0` with a plan summary. `step3.tfvars` turns on
`pocketid_oidc_enabled` and `coder_external_auth_enabled`; it also leaves
`coder_template_enabled` commented out, matching the note in
`terraform-dev/step3.tfvars:6-7` that `coderd_template` is itself commented
out in `terraform/coder-workspaces.tf` — Coder templates are pushed with the
Coder CLI separately, not through this plan.

- [ ] **Step 3: Apply step 3**

```bash
devbox run -- terraform -chdir=terraform-dev apply \
  -var-file=step1.tfvars -var-file=step2.tfvars -var-file=step3.tfvars \
  -var="argocd_dex_github_enabled=false"
```

Expected: exits `0`, `Apply complete!`.

- [ ] **Checkpoint**

No git-trackable files changed. Note "Coder external auth + Pocket ID OIDC
clients applied" and move to Task 8.

---

### Task 8: Full-stack smoke test

**Reads:** none new
**Writes:** none

**Produces:** a single pass/fail signal that the whole bootstrap (Tasks 1–6,
and 7 if run) is in the state the docs promise.
**Consumes:** every prior task's cluster state.

- [ ] **Step 1: Node and platform namespace health**

```bash
devbox run -- kubectl get nodes
devbox run -- kubectl get pods -A | grep -Ev 'Running|Completed'
```

Expected: first command shows the `k3d` node(s) `Ready`; second command
prints **only its own header line** (no pods outside `Running`/`Completed`).
Any other line is a real failure to investigate before declaring the
bootstrap done.

- [ ] **Step 2: Argo CD application health summary**

```bash
devbox run -- kubectl -n argocd get applications \
  -o custom-columns=NAME:.metadata.name,SYNC:.status.sync.status,HEALTH:.status.health.status
```

Expected: `root-app` is `Synced`/`Healthy`. Record any other row that is not
`Synced`/`Healthy` as a known gap (see Task 6 Step 3's note on apps needing
secrets) rather than a bootstrap failure — this plan's scope ends at a
Healthy root Application + ApplicationSet.

- [ ] **Checkpoint**

No git-trackable files changed. This is the terminal "done" state for the
bootstrap; proceed to Task 9 only when you're ready to tear the cluster down.

---

### Task 9: Tear down the cluster

**Reads:** none new
**Writes:** deletes all Kubernetes objects created above; deletes
`./kubeconfig`; deletes the `k3d` Docker containers/network

**Produces:** a clean slate — safe to re-run this whole plan from Task 2.
**Consumes:** every prior task (this is the reverse of all of them).

- [ ] **Step 1: Destroy the Terraform-managed resources first**

```bash
devbox run -- terraform -chdir=terraform-dev destroy \
  -var-file=step1.tfvars -var-file=step2.tfvars -var-file=step3.tfvars \
  -var="argocd_dex_github_enabled=false"
```

Expected: exits `0`, ending with `Destroy complete! Resources: N
destroyed.` Pass every `-var-file` you applied with (fewer flags are fine if
you stopped at Task 4 or 6 — Terraform only destroys what's in state).
Destroying before deleting the cluster lets Terraform run real `kubectl
delete`-equivalent calls against a live API instead of orphaning finalizers.

- [ ] **Step 2: Delete the k3d cluster**

```bash
devbox run -- just k3d-down
```

Expected: exits `0`. Internally this runs `k3d cluster delete
homelab-sandbox` (ignoring "already gone" errors) and removes `./kubeconfig`
(`justfile:48-55`).

- [ ] **Step 3: Verify the clean slate**

```bash
devbox run -- just k3d-status
```

Expected: exits non-zero (`k3d cluster get homelab-sandbox` reports no such
cluster) — this is the documented behavior of `k3d-status` when the cluster
is absent (`justfile:57-67`), confirming teardown succeeded.

- [ ] **Checkpoint**

No git-trackable files changed (and the gitignored `terraform.tfvars`,
`.tfstate*`, `kubeconfig` files this plan created in Tasks 2–3 are now gone
too, or safe to leave for a future re-run — they're all gitignored either
way). Bootstrap plan complete.

---

## Self-Review

**Spec coverage:** every section of `docs/terraform-dev-bootstrap.md` maps to
a task — "Before any plan" → Tasks 1–3, "Step 1" → Task 4–5, "Step 2" → Task
6, "Step 3" → Task 7. `docs/k3d-dev-cluster.md`'s "Order of operations" (Docker
→ `k3d-up` → `k3d-env` → `terraform-dev` → reverse teardown) is Tasks 1, 2,
4/6/7, 9 in that same order. The two documented CRD gotchas
(`argocd_root_app_enabled`, `tailscale_dnsconfig_enabled`) are called out in
Global Constraints and enforced by the staged `-var-file`s. The
`argocd_dex_github_enabled` precondition and the `pocketid_api_token` length
validation — both real `terraform plan`-time failures a first-time operator
will hit by following the docs literally — are called out explicitly with
their exact source locations and a concrete workaround.

**Placeholder scan:** every step has a runnable, copy-pasteable command and a
concrete expected output/exit code; no "add appropriate error handling" or
"similar to Task N" placeholders.

**Consistency:** cluster name (`homelab-sandbox`), kubeconfig path
(`./kubeconfig`), namespaces (`argocd`, `tailscale`, `sops`), tfvars file
names (`step1.tfvars`/`step2.tfvars`/`step3.tfvars`), and the
`-var="argocd_dex_github_enabled=false"` override are used identically across
every task that references them.

## Execution Handoff

Plan complete and saved to
`docs/superpowers/plans/2026-10-07-local-k3d-dev-cluster-bootstrap.md`. Two
execution options:

**1. Subagent-Driven (recommended)** - dispatch a fresh subagent per task,
review between tasks, fast iteration

**2. Inline Execution** - execute tasks in this session using
`executing-plans`, batch execution with checkpoints

**Which approach?**
