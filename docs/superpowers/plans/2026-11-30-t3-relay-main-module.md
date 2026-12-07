# T3 relay in the main Terraform module Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `terraform/` creates the T3 relay's Terraform-owned objects behind `t3_relay_enabled`, so homelab-infra can enable the relay on prod with one flag; machines connect through relay channels and the image comes from the CI-published GHCR build.

**Architecture:** Move the six resources from `examples/complete/t3-relay.tf` into `terraform/t3-relay.tf` (same resource names, so `moved` blocks are one-liners). The module turns `app-t3-relay` on itself. The chart switches to the GHCR image with channels on and manual endpoints off; the e2e smoke drops the egress Service and asserts the channel endpoint.

**Tech Stack:** Terraform 1.15 (`tls`, `kubernetes`, `trozz/pocketid`), Argo CD ApplicationSet, bjw-s app-template 4.6.2, bash, GitHub Actions.

**Spec:** `docs/superpowers/specs/2026-11-30-t3-relay-main-module-design.md` (read it first; it holds the owner's decisions and the safety constraints).

## Global Constraints

- Run every command from the repo root inside devbox: `devbox run -- <cmd>`.
- **Never recreate the k3d cluster, the `t3-relay` namespace, the Tailscale Ingress or its proxy** (`docs/agents/tailscale-certificates.md`). `examples/complete` is an example and carries no `moved` blocks (owner ruling): do **not** apply this branch's Terraform to the live sandbox state, because without a state move it would destroy the root-level namespace and Ingress. The only live Terraform change allowed is the revision pin, made from the **old-code checkout** (`/workspaces/homelab-sandbox-101`, which holds the state).
- Module variables: `<component>_enabled`, `bool`, default `false`. Gate Pocket ID objects on `var.pocketid_oidc_enabled && var.t3_relay_enabled` (issue #109); `depends_on` the seed group `pocketid_group.immich_users`.
- No new `variable` under `examples/` (the existing `t3_relay_enabled` stays). No host or tailnet name under `argocd/` (ADR-035).
- Image: `ghcr.io/vymarkov/t3-code-relay`, tag `t3-self-hosted-connect-service-9807e81792b15946e5b8c9cf47d3e3f97fde74e4`, `pullPolicy: IfNotPresent`. Env: `RELAY_CHANNELS: "true"`, `RELAY_MANUAL_ENDPOINTS: off`.
- Relay origin: `https://t3-relay${local.ts_suffix}.${local.base_domain}`; issuer `local.pocket_id_app_url`; audience and client id `t3-code`.
- Commits: conventional (`type(scope): subject`, header within 100 chars). Use `[skip ci]` on intermediate commits that are not pushed for review; the final push for review must not carry it (AGENTS.md "When to skip CI").
- Do not push, open a PR, or change the cluster before Task 6. Task 6 says what is allowed.
- The six objects (same names in root and module): `kubernetes_namespace_v1.t3_relay`, `kubernetes_config_map_v1.t3_relay_config`, `tls_private_key.t3_relay_mint`, `kubernetes_secret_v1.t3_relay_mint`, `pocketid_group.t3_relay_users`, `pocketid_client.t3_relay`. All are `count`-gated.

## Review Focus

1. Someone running `provision` on the existing sandbox state from this branch destroys the namespace, Ingress and certificate. The example has no `moved` blocks, so Task 6 documents the one-time `terraform state mv` in the runbook; the check is a grep for it.
2. Consumers that leave the flag off (prod, DR, onepassword) must see no new resource and no change to the ApplicationSet patches. Task 1 checks the `count` gates; Task 4 runs the overlay check against `origin/master`.
3. `t3_relay_enabled = true` with `pocketid_oidc_enabled = false` must create no Pocket ID group or client. Task 1 checks the count expressions.
4. The ConfigMap origin must equal the chart's Ingress host, for `env = prod` (no suffix) and a non-prod env (`-<env>`). Both come from `local.ts_suffix`; Task 1 checks that the module and the ApplicationSet use that one local, Task 3 checks the planned value.
5. A fresh-state plan with the flag **off** must create none of the six objects and add no `app-t3-relay` override. Task 3 checks both flag values.

---

### Task 1: Module resources, flag and provider

**Files:**
- Create: `terraform/t3-relay.tf`
- Modify: `terraform/variables.tf`, `terraform/providers.tf`, `terraform/argocd.tf`, `terraform/.terraform.lock.hcl`

**Interfaces:**
- Produces: variable `t3_relay_enabled` (bool, default `false`); locals `t3_relay_origin`, `t3_relay_client_id`, `t3_relay_oidc`; the six objects above with the names in Global Constraints; `local.argocd_app_enable_overrides` (set) that `argocd.tf` uses for the ApplicationSet patch instead of `var.argocd_app_enable_overrides` directly.

- [ ] **Step 1: Write the failing check**

Run: `grep -c 't3_relay' terraform/t3-relay.tf`
Expected: FAIL (`No such file`).

- [ ] **Step 2: Add the provider and variable.** In `terraform/providers.tf` add `tls = { source = "hashicorp/tls", version = "~> 4.1" }` to `required_providers`. In `terraform/variables.tf` add `t3_relay_enabled` (description: opt-in T3 Connect relay, ADR-039; default `false`).

- [ ] **Step 3: Create `terraform/t3-relay.tf`** by moving the resources and locals from `examples/complete/t3-relay.tf`, with these changes: origin and issuer come from `local.ts_suffix`, `local.base_domain`, `local.pocket_id_app_url` (no `local.secrets`, no `module.k8s.`); `count` uses `var.t3_relay_enabled`; `local.t3_relay_oidc = var.t3_relay_enabled && var.pocketid_oidc_enabled`; the group keeps `depends_on = [pocketid_group.immich_users]`. Keep the comment that the mint pair is an ADR-039 TF-seeded Secret.

- [ ] **Step 4: Wire the Argo opt-in.** In `terraform/argocd.tf` add `local.argocd_app_enable_overrides = setunion(var.argocd_app_enable_overrides, var.t3_relay_enabled ? ["app-t3-relay"] : [])` and use it where `var.argocd_app_enable_overrides` is used (lines 68-76).

- [ ] **Step 5: Refresh the module lock file.** Run `devbox run -- terraform -chdir=terraform init -backend=false -input=false` and keep the added `hashicorp/tls` entry; do not use `-upgrade`. Then `terraform -chdir=terraform providers lock` for the platforms the file already lists.

- [ ] **Step 6: Verify**

Run: `devbox run -- terraform -chdir=terraform fmt -check -recursive && devbox run -- terraform -chdir=terraform validate`
Expected: no output from `fmt`, `Success! The configuration is valid.`

Run (count expressions): `grep -nE 'count += ' terraform/t3-relay.tf`
Expected: five lines use `var.t3_relay_enabled`, two (`pocketid_group`, `pocketid_client`) use `local.t3_relay_oidc`.

Run: `grep -nE 'ts_suffix|tsSuffix' terraform/t3-relay.tf terraform/argocd.tf`
Expected: `t3-relay.tf` builds the origin from `local.ts_suffix` and `local.base_domain`, and `argocd.tf` injects `local.ts_suffix` as `global.tsSuffix` (one source for both).

Run: `bash scripts/check-terraform-module.sh && bash scripts/test-check-terraform-module.sh`
Expected: exit 0.

- [ ] **Step 7: Commit**

```bash
git add terraform/ && git commit -m "feat(t3-relay): create the relay objects in the main module [skip ci]"
```

### Task 2: examples/complete uses the module, with `moved` blocks

**Files:**
- Delete: `examples/complete/t3-relay.tf`
- Modify: `examples/complete/main.tf`, `examples/complete/providers.tf`, `examples/complete/variables.tf`, `examples/complete/.terraform.lock.hcl`, `examples/disaster-recovery/.terraform.lock.hcl`, `examples/onepassword/.terraform.lock.hcl`

**Interfaces:**
- Consumes: module variable `t3_relay_enabled` (Task 1).
- Produces: nothing new. No `moved` blocks (an example stays free of migration code; owner ruling).

- [ ] **Step 1: Write the failing check**

Run: `test ! -e examples/complete/t3-relay.tf && grep -c 't3_relay_enabled *= *var.t3_relay_enabled' examples/complete/main.tf`
Expected: FAIL (the file still exists, and the pass-through is missing).

- [ ] **Step 2: Edit `examples/complete/main.tf`.** Pass `t3_relay_enabled = var.t3_relay_enabled` to `module "k8s"`; delete the `argocd_app_enable_overrides = ...` line (the module does it); keep `k3d_tailscale_dnsconfig` and the CoreDNS stub.

- [ ] **Step 3: Delete `examples/complete/t3-relay.tf`; update `examples/complete/providers.tf`.** Remove the `tls` entry and the root `provider "pocketid"` block (nothing at root uses them now). Update the `t3_relay_enabled` description in `variables.tf` (it is no longer "never add to terraform/").

- [ ] **Step 4: Refresh the three consumer lock files** with `terraform -chdir=<dir> init -backend=false -input=false` (no `-upgrade`), then `providers lock` for the platforms each file already lists.

- [ ] **Step 5: Verify**

Run: `for d in examples/complete examples/disaster-recovery examples/onepassword; do devbox run -- terraform -chdir=$d init -backend=false -input=false >/dev/null && devbox run -- terraform -chdir=$d validate; done`
Expected: `Success! The configuration is valid.` three times.

Run: `devbox run -- terraform fmt -check -recursive examples terraform`
Expected: no output.

- [ ] **Step 6: Commit**

```bash
git add examples/ && git commit -m "refactor(t3-relay): examples/complete consumes the module resources [skip ci]"
```

### Task 3: Prove the module creates the six objects, and only when asked (fresh-state plan)

**Files:** none (verification). Plan against an **empty** state in a scratch copy; nothing is applied and the live state is never read for writing.

**Interfaces:**
- Consumes: Tasks 1 and 2.

- [ ] **Step 1: Stage a scratch copy.** Copy `examples/complete/` to a scratch directory (without any `terraform.tfstate`, `.terraform/` or override file), run `terraform init -backend=false -input=false`, and read `examples/complete/justfile` for the arguments `provision` passes (env name, age key). Plan with the same arguments plus `-no-color -out=<scratch>/on.plan` and `-var t3_relay_enabled=true`, then again with `=false` into `off.plan`.

- [ ] **Step 2: Check the flag on**

Run: `terraform show -no-color <scratch>/on.plan | grep -E '# (kubernetes_namespace_v1|kubernetes_config_map_v1|tls_private_key|kubernetes_secret_v1|pocketid_group|pocketid_client)\.t3_relay|RELAY_PUBLIC_ORIGIN'`
Expected: six `will be created` lines under `module.k8s.` (the two Pocket ID ones only if `pocketid_oidc_enabled` is on in the example) and a `RELAY_PUBLIC_ORIGIN` equal to `https://t3-relay-<env>.<base_domain>`, the host the chart's Ingress uses.

- [ ] **Step 3: Check the flag off**

Run: same grep on `off.plan`.
Expected: no `t3_relay` line, and `app-t3-relay` absent from the planned ApplicationSet patch.

- [ ] **Step 4: Commit nothing.** Record both plan summaries for the PR body.

### Task 4: Chart values, image and channels

**Files:**
- Modify: `argocd/apps/t3-relay/values.yaml`

**Interfaces:**
- Produces: the image and env in Global Constraints.

- [ ] **Step 1: Write the failing check**

Run: `devbox run -- yq '.controllers.relay.containers.relay.env.RELAY_CHANNELS' argocd/apps/t3-relay/values.yaml`
Expected: `false` (FAIL against the target `true`).

- [ ] **Step 2: Edit** `image.repository`, `image.tag`, `pullPolicy`, `RELAY_CHANNELS`, `RELAY_MANUAL_ENDPOINTS` to the Global Constraints values. Update the file's header comment (image is published by CI, not built locally; channels carry the machines). Do not touch the Ingress host or the Reloader annotations.

- [ ] **Step 3: Verify**

Run: `devbox run -- yq '[.controllers.relay.containers.relay.image.repository, .controllers.relay.containers.relay.image.pullPolicy, .controllers.relay.containers.relay.env.RELAY_CHANNELS, .controllers.relay.containers.relay.env.RELAY_MANUAL_ENDPOINTS] | join(" ")' argocd/apps/t3-relay/values.yaml`
Expected: `ghcr.io/vymarkov/t3-code-relay IfNotPresent true off`.

Run the CI scripts: `for s in check-homepage-appset check-homepage-tf check-homepage-manifests check-gha-runners check-argocd-code-repo check-backstage; do devbox run -- ./scripts/$s.sh || echo FAIL $s; done; devbox run -- ./scripts/check-features-overlays.sh --against origin/master`
Expected: no `FAIL`, last command exits 0.

- [ ] **Step 5: Commit**

```bash
git add argocd/apps/t3-relay/values.yaml && git commit -m "feat(t3-relay): run the CI image with channels on [skip ci]"
```

### Task 5: Smoke, e2e client and the image workflow

**Files:**
- Modify: `images/t3-relay/smoke.sh`, `images/t3-relay/e2e-client.mjs`, `.github/workflows/build-t3-relay-image.yml`

**Interfaces:**
- Produces: e2e-client passes when `env.endpoint.providerKind === "t3_relay"` and `env.endpoint.httpBaseUrl.startsWith(relay + "/env/")`, message `listed with its relay channel endpoint`; the workflow tag is `<branch with "/" replaced by "-">-<sha>`.

- [ ] **Step 1: Write the failing check**

Run: `grep -c 'egress' images/t3-relay/smoke.sh`
Expected: non-zero (target `0`).

- [ ] **Step 2: smoke.sh.** Remove `egress_created`, its cleanup block, the egress Service creation block and the reach retry loop; keep the `relay pod -> host URL` line as informational (one attempt). Leave Tailscale Serve and the host container as they are.

- [ ] **Step 3: e2e-client.mjs.** Change the visibility assertion at the line containing `providerKind === "manual"` to the channel condition above, and its message.

- [ ] **Step 4: Workflow.** Add a step before "Image tag" in both jobs that exports `branch=${BRANCH//\//-}` from `inputs.branch` and use that output in the `type=raw` tag value.

- [ ] **Step 5: Verify**

Run: `bash -n images/t3-relay/smoke.sh && node --check images/t3-relay/e2e-client.mjs && grep -c egress images/t3-relay/smoke.sh`
Expected: no error, then `0`.

Run: `BRANCH=feat/adr-039-x bash -c 'echo "${BRANCH//\//-}"'`
Expected: `feat-adr-039-x`.

Run: `(command -v actionlint && actionlint .github/workflows/build-t3-relay-image.yml) || echo "actionlint not installed: review the YAML by eye"`
Expected: no findings, or the fallback message.

- [ ] **Step 6: Commit**

```bash
git add images/ .github/ && git commit -m "feat(t3-relay): e2e checks the channel endpoint, tag survives slashes [skip ci]"
```

### Task 6: ADR-039, docs, live verification, PR

**Files:**
- Create: `docs/decisions/ADR-039-t3-relay-main-module.md`
- Modify: `docs/decisions/ADR-038-t3-relay-k3d.md` (status note), `docs/agents/secret-exceptions.md`, `AGENTS.md` (secret-exceptions paragraph), `docs/runbooks/t3-relay-k3d.md`, any ADR index file

**Interfaces:**
- Consumes: Tasks 1-5.

- [ ] **Step 1: ADR-039** following `.agents/skills/writing-an-adr/SKILL.md` (then `docs/agents/adr-guidelines.md`): context, decisions exactly as in the spec, supersedes ADR-038 "channels off" and "option 1 egress", the prod mint-key exception, risks (key regeneration, single pod, certificates), prerequisites (published public image, in-cluster `ts.net`, amd64 nodes), and the homelab-infra snippet `t3_relay_enabled = true` with `pocketid_oidc_enabled = true`.

- [ ] **Step 2: Docs.** Add the exception to `docs/agents/secret-exceptions.md` and to the exceptions sentence in `AGENTS.md`; add to the runbook: egress removed, channels, how to enable on prod, how to publish the image (`workflow_dispatch`, `push: true`, then make the package public and pin tag and digest); mark ADR-038 as partly superseded. Find the ADR index with `grep -rl 'ADR-038' docs README.md` and add ADR-039 where ADR-038 is listed.

- [ ] **Step 3: Local checks.** Re-run Task 4's script loop and Task 1's module guard. Expected: all exit 0. Commit the ADR and docs: `git add docs AGENTS.md && git commit -m "docs(t3-relay): ADR-039 relay in the main module [skip ci]"`.

- [ ] **Step 4: Existing sandbox state (document, do not apply).** Add to the runbook the one-time commands that carry the old root-level objects into the module without destroying them, for an operator whose state predates this change: `terraform state mv` for each of the six addresses to `module.k8s.<same address>` (run from the root module directory, after a state backup). Do not run them on the live sandbox.

- [ ] **Step 5: Live smoke with channels.** The cluster's Argo root tracks `feat/adr-038-t3-relay-k3d` (host `v2`), so the new chart values do not reach it. Use a throwaway branch that is this branch plus the temporary `v2` host commit (`943f5f3`), point the root app at it from the **old-code checkout** (`/workspaces/homelab-sandbox-101`, which holds the state; edit its `argocd_code_revision_override.tf`, and the plan must show only that one change), run `T3_E2E=1 T3_CLI_IMAGE=t3-cli:<sha> bash images/t3-relay/smoke.sh` with no egress Service and the local image retagged `ghcr.io/vymarkov/t3-code-relay:<tag>` and imported with `k3d image import`, then restore the previous revision and delete the throwaway branch. Pushing a throwaway branch and changing the root revision are outward actions: ask the owner first if they have not already approved them in this session.
Expected: `failed checks: 0`, the environment listed as `t3_relay`, no egress Service in `t3-relay`.

- [ ] **Step 6: Final state check.** Restore the previous pin the same way. Ingress host, proxy pod and certificate unchanged; `app-t3-relay` Synced/Healthy on the restored revision; no leftover throwaway objects.

- [ ] **Step 7: Push and PR.** Push this branch without `[skip ci]` in the last commit (add `git commit --allow-empty -m "ci: run checks"` if needed). Open the PR with `gh pr create --base feat/adr-038-t3-relay-k3d-pr --head feat/adr-039-t3-relay-module` (stacked on #137; retarget to `master` after #137 merges). The PR body lists: the plan summary (Task 3), the live results (Steps 5-6), the prerequisites, and the key-regeneration risk. Wait for all checks to pass before marking ready.
