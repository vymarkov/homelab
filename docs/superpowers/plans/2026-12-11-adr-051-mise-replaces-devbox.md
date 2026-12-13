# Replace Devbox with mise (ADR-051) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans
> to implement this plan task by task. Repo skills that apply:
> `testing-app-changes`, `committing-and-pushing`, `writing-an-adr` §5
> (rollout plan), `justfile` (the `justfile` message edit). Steps use checkbox
> (`- [ ]`) syntax for tracking.

**Goal:** `mise.toml` + `mise.lock` replace `devbox.json` + `devbox.lock` in
every environment (laptop, devcontainer, ARC runner image, Cursor agents,
CI check workflows) with today's versions; Nix and Devbox leave the repo.

**Architecture:** one root `mise.toml` (ADR block verbatim) and a committed
`mise.lock` for `linux-x64,linux-arm64,macos-arm64`. CI uses
`jdx/mise-action` pinned by SHA; images install with `mise install --locked`
and put mise shims on `PATH`; docs say `mise exec -- <cmd>`.

**Tech stack:** mise 2026.12.6, `jdx/mise-action` v5.6.0, aqua/core backends,
Dev Container CLI / DevPod, Docker buildx, GitHub Actions, k3d
`homelab-sandbox` on DevPod `homelab-sandbox-105`.

**Spec:** [2026-12-11-adr-051-mise-replaces-devbox-design.md](../specs/2026-12-11-adr-051-mise-replaces-devbox-design.md).
**Decision record:** [ADR-051](../../decisions/ADR-051-mise-replaces-devbox.md)
(Accepted by the owner 2026-12-11). **Work item:**
[issue #195](https://github.com/vymarkov/k8s-homelab/issues/195) — use
`Refs #195` in the PR body.

## Global constraints

- **One PR**, branch `feat/adr-051-mise-replaces-devbox` (from `master`
  `ebd0f59`). T1 → T4 are its commits after this plan commit. Not merged
  without the owner's approval; ADR status is not changed.
- **No version bumps.** `mise.toml` is the ADR block byte for byte. Do not
  edit `devbox.json` content (it is only deleted in T3). The new mise pin
  (2026.12.6) is a new pin, not a bump.
- **No secrets** in files, logs, or the PR. `.env` stays gitignored; never
  print its values (key names only).
- **Do not edit history:** `docs/decisions/**`, `docs/superpowers/**` (other
  than the two files of this plan commit), `CHANGELOG.md`.
- **Do not install personal tools** (nvim flake, zellij, lazygit,
  github-copilot-cli, cursor-cli, opencode, httpie, git-open, bat, k9s,
  kubectx) anywhere in this repo. The PR description says what the owner adds
  to the dotfiles repo (T5.4).
- **Sandbox:** only `homelab-sandbox-105` (SSH `homelab-sandbox-105.devpod`).
  The coordinator holds the lease for #195: do not claim or release leases;
  never touch another sandbox. Never recreate k3d, delete an Ingress, or
  `kubectl patch/edit` the `root` Application.
- **Production:** no publish to GHCR, no change to `gha-runners`, no Terraform
  outside the sandbox state checkout (spec D2, D7).
- Commits: Conventional Commits, header ≤ 100 chars. The PR changes more than
  docs: T1–T4 carry **no** `[skip ci]`; each push is its own push so CI runs.
  PR opened as a **draft**; `gh pr ready` only when every check is green.
- On GitHub write "owner", never the owner's name.

| Pinned | Value |
| --- | --- |
| `mise.toml` | ADR-051 Decision block (15 tools, `min_version = "2026.12.0"`, `[settings] lockfile = true`, `[env] _.file = ".env"`) |
| `mise.lock` platforms | `linux-x64,linux-arm64,macos-arm64` |
| mise | `2026.12.6` (action `version:`, devcontainer Feature `version`, runner `ARG MISE_VERSION`) |
| `jdx/mise-action` | `138657d3802327733c2c415677eb495ff96a46ca # v5.6.0` |
| CI drift absorbed | yq 4.45.4 → **4.52.2**; Go `1.24`/`1.24.4` → **1.24.13** |
| PR title | `feat(tooling)!: replace Devbox with mise for pinned tools (ADR-051)` |

Expected versions (T1.3 and T5 parity):

| Tool | Command | Must contain |
| --- | --- | --- |
| terraform | `terraform version` | `1.15.0` |
| helm | `helm version --short` | `v3.19.1` |
| kubectl | `kubectl version --client` | `v1.33.3` |
| k3d | `k3d version` | `v5.9.0` |
| sops | `sops --version` | `3.11.0` |
| age | `age --version` | `v1.3.1` |
| argocd | `argocd version --client --short` | `v3.1.9` |
| yq | `yq --version` | `4.52.2` |
| kustomize | `kustomize version` | `v5.7.0` |
| gomplate | `gomplate --version` | `4.3.3` |
| just | `just --version` | `1.58.0` |
| gh | `gh --version` | `2.92.0` |
| go | `go version` | `go1.24.13` |
| docker-cli | `docker --version` | `27.4.1` |
| coder | `coder version` | `2.34.7` |

## Review focus

1. `mise.toml` equals the ADR block; `mise.lock` covers three platforms and
   `mise lock --check` passes.
2. CI check scripts pass on yq 4.52.2 and Go 1.24.13 (the drift the ADR names).
3. R1: `mise exec` loads `.env` and overrides `KUBECONFIG`; docs and the
   sandbox skill carry the STOP check; owner question in the PR.
4. Images: no Nix/Devbox layer; shims on `PATH`; devcontainer installs after
   the `~/.local` volume mounts.
5. Deviations D1–D8 (spec) are listed in the PR description.

---

## T0 — Preflight (no repo changes)

- [ ] **0.1** `git status -sb` → on `feat/adr-051-mise-replaces-devbox`,
  clean; `git log --oneline -1 origin/master` is `ebd0f59` or later and
  ADR-051 on it says Accepted. If `master` moved, `git rebase origin/master`
  before T1 (no other branch is touched).
- [ ] **0.2** mise ≥ 2026.12.0 locally. The workstation's packaged mise is
  2026.10.17 (fails `min_version`). Use a pinned binary in the scratch dir,
  not a system install:
  ```bash
  S=<scratch>; curl -fsSL https://mise.run | MISE_VERSION=v2026.12.6 MISE_INSTALL_PATH="$S/bin/mise" sh
  export PATH="$S/bin:$PATH"; mise --version   # 2026.12.6
  ```
- [ ] **0.3** Re-run the ADR's "unused here" greps; a hit means keep the
  tool and record it in the PR:
  ```bash
  git grep -nwE 'psql|pg_dump|pg_restore' -- scripts justfile '*.just' .github   # expect 0
  git grep -nwE 'flock|getopt|column|script' -- scripts justfile   # review by hand: comments and prose are not calls
  ```
- [ ] **0.4** Save the baseline hit list for the per-commit checks:
  `git grep -il devbox > "$S/devbox-before.txt"; wc -l "$S/devbox-before.txt"` (96).
- [ ] **0.5** `gh variable list` → record `RUNNER_LABEL` (`k3d-runner` on
  2026-12-11). With it not `gha-runners`, mise-action on ARC stays unproven
  (ADR test plan 8; say so in the evidence).

## T1 — `feat(tooling)!: pin tools in mise.toml and run CI checks through mise (ADR-051)`

Body footer (one line): `BREAKING CHANGE: cursor-self-hosted-agents start.sh runs mise install instead of devbox install; see docs/rollouts/ADR-051-mise-replaces-devbox.md`.
Do not quote the skip marker anywhere in the body.

### 1a. Pins

- [ ] **1.1** Create `mise.toml` with the ADR block verbatim (including the
  `# ADR-045 may swap this for opentofu` comment).
- [ ] **1.2** `mise trust --yes mise.toml && mise lock --platform linux-x64,linux-arm64,macos-arm64`
  → `mise.lock` exists; `grep -c '^\[\[tools\.' mise.lock` ≥ 15; each tool
  has entries for the three platforms (go via `core:` may record URLs
  differently; note what it records).
- [ ] **1.3** Fresh-dir parity (no `.env`, R4):
  ```bash
  git worktree add "$S/wt" HEAD && cp mise.toml mise.lock "$S/wt/" && cd "$S/wt"
  mise trust --yes mise.toml && mise install --locked && mise lock --check
  # then each command of the Expected-versions table under `mise exec --`
  ```
  Every row matches. `git worktree remove "$S/wt"` after.

### 1b. Docs, skills, agent instructions

Mechanical part, then hand edits:

```bash
live=$(git grep -il 'devbox run' -- . ':!docs/decisions' ':!docs/superpowers' ':!CHANGELOG.md')
sed -i 's/devbox run -- /mise exec -- /g; s/devbox run just /mise exec -- just /g' $live
```

Then each file below by hand (wording, `devbox shell`, `devbox.json`):

| File | Change |
| --- | --- |
| `AGENTS.md` | Toolchain: "All tools are pinned in `mise.toml` (+ `mise.lock`); run commands with `mise exec --` or in an activated shell." |
| `.github/copilot-instructions.md` | Same wording as `AGENTS.md`. |
| `docs/agents/environment.md` | Toolchain section: mise wording; key tools list drops `k9s`, `kubectx`, uses `docker-cli 27.4.1`, adds `yq 4.52.2`; add the shell-check rule (spec "Agent docs") and the R1 note: "`mise exec` loads `.env` and its values override exported ones. Before Terraform or kubectl against k3d: `mise exec -- printenv KUBECONFIG KUBE_CONFIG_PATH` must print the k3d kubeconfig; otherwise stop." |
| `docs/agents/sandbox-testing.md` | L32–40: `mise exec -- just mailpit-otp`; `mise exec -- bash -c '…'` not `bash -lc`. |
| `docs/agents/argocd.md`, `docs/agents/tailscale-certificates.md` | sed output only; check `eval "$(mise exec -- just k3d-env)"` reads right. |
| `.agents/skills/changing-app-secrets/SKILL.md` | L52 "Run everything inside `devbox shell`" → "Run everything through `mise exec --` (or an activated shell)". |
| `.agents/skills/committing-and-pushing/SKILL.md` | "inside devbox" → "through mise"; commands from sed. |
| `.agents/skills/justfile/SKILL.md` | L95 "devbox-pinned" → "mise-pinned"; L101 "devbox" → "mise". |
| `.agents/skills/testing-app-changes/SKILL.md` | Step 1 "inside devbox … from `devbox.json`" → "through `mise exec --` … from `mise.toml`"; steps 2/5/8 commands from sed; add to step 2 the R1 STOP check; add to steps 5 and 8 one line: "State checkout without `mise.toml` (older `master`): `mise exec terraform@<pin> -- terraform …` with the pin from `mise.toml`." |
| `README.md` | Prerequisites: mise instead of devbox (`curl https://mise.run \| sh`, `mise trust`, `mise install`); `devbox shell` → activated shell. |
| `docs/development-environment.md` | L3–6: pins in `mise.toml`; `docker-cli 27.4.1`; devcontainer runs `mise install` after create. |
| `docs/k3d-dev-cluster.md` | "pinned in `devbox.json`" → "pinned in `mise.toml`". |
| `docs/oidc-pocket-id.md` | L36 "(devbox loads `.env`)" → "(mise loads `.env` through `[env]`)"; sed lines. **`check-homepage-tf.sh` greps this file:** run it after. |
| `docs/sops-age-secrets.md` | L134–135 activated shell; L189–204 CI example → `jdx/mise-action@<SHA> # v5.6.0` + `mise exec -- sops …` / `mise exec -- terraform …`. |
| `docs/backstage-coder-token.md` | L23–39: "`mise.toml` pins `coder@2.34.7`"; "via **mise** (`mise exec -- just …`)". |
| `docs/argocd-cli-login.md`, `docs/runbooks/t3-relay-k3d.md` (L4 "inside devbox" → "through mise"), `docs/sops-age-key-bootstrap.md`, `docs/testing/ui-checks.md` (L40 "Run `just` through `mise exec --` so k3d is on PATH"), `examples/complete/README.md` (L37–38 same), `examples/onepassword/README.md` | sed output plus the named wording. |

- [ ] **1.4** Apply the table. Then
  `git grep -n 'devbox' -- docs/agents .agents AGENTS.md README.md docs/*.md docs/runbooks docs/testing examples .github/copilot-instructions.md`
  → no output.

### 1c. Scripts, justfile, Cursor, module

- [ ] **1.5** `justfile` L27 message: "Update gh in mise.toml, then run mise install." (`justfile` skill: no new literals elsewhere.)
- [ ] **1.6** `scripts/secrets-init.sh` L22: "(run through mise exec -- or an activated mise shell)".
- [ ] **1.7** `.cursor/install.sh` per spec: header comment (image has mise,
  stow, DinD); `.env` seed comment names mise `[env]`; remove
  `NIX_PROFILE_SH`, both Nix/devbox presence checks, the
  `/etc/profile.d/nix-single-user.sh` and `/etc/bash.bashrc` edits; add
  `command -v mise` check; `echo "install: running mise install"`;
  `mise trust --yes mise.toml`; `mise install --locked`; final line
  "Use 'mise exec -- <cmd>' or an activated shell (eval \"\$(mise activate bash)\")."
- [ ] **1.8** `.cursor/start-docker.sh` L72 comment → `mise exec -- docker`.
- [ ] **1.9** `terraform/modules/cursor-self-hosted-agents/start.sh`: header
  L4 "installs the mise toolchain"; L88–96 becomes
  ```bash
  # Install the pinned toolchain (mise.toml / mise.lock in the workspace).
  if [ -f "${WORKER_DIR}/mise.toml" ] && command -v mise >/dev/null 2>&1; then
    echo "Running mise install..."
    (
      cd "${WORKER_DIR}"
      [ -f .env ] || cp .env.example .env
      mise trust --yes mise.toml
      mise install --locked
    ) || echo "WARNING: mise install failed; just/k3d/kubectl may be unavailable until 'mise install' succeeds"
  fi
  ```
  `bash -n` both scripts; `shellcheck` if present.

### 1d. CI check workflows

Step to insert (after `actions/checkout`, replacing every setup/`go install`
step listed in the spec table):

```yaml
      - uses: jdx/mise-action@138657d3802327733c2c415677eb495ff96a46ca # v5.6.0
        with:
          version: 2026.12.6
```

- [ ] **1.10** `homepage-checks.yaml`: header comment → "Tools: jdx/mise-action
  from the root mise.toml/mise.lock; scripts expect go, yq, kustomize, helm,
  terraform, grep on PATH"; remove `setup-go`, `setup-terraform`,
  `setup-helm`, "Install yq and kustomize"; add the step; add `mise.toml`
  and `mise.lock` to both path lists.
- [ ] **1.11** `helm-charts.yaml`: remove `setup-helm`, `setup-go`,
  "Install yq"; add the step; add `mise.toml`, `mise.lock` to both path lists.
- [ ] **1.12** `sops-config.yaml`: header "sops version matches devbox.json" →
  "sops comes from the root mise.toml"; remove `setup-go`, "Install sops";
  add the step; add `mise.toml`, `mise.lock` to both path lists.
- [ ] **1.13** `secrets-checks.yaml`: remove the comment and "Install
  gomplate"; add the step.
- [ ] **1.14** `terraform-module.yaml`: add the step (yq for
  `check-fork-safe-workflows.sh`, spec).
- [ ] **1.15** `release.yaml`: unchanged (no mise-action; ADR `cache: false`
  rule not applicable). Note it in the PR.
- [ ] **1.16** `bash scripts/test-check-fork-safe-workflows.sh && bash scripts/check-fork-safe-workflows.sh`
  → pass (no owner literal, `RUNNER_LABEL` guard untouched).

### 1e. Local checks, commit, push, draft PR

- [ ] **1.17** Local equivalents through mise (also the T5 item-3 branch
  output; save it):
  ```bash
  mise exec -- bash -c 'for s in scripts/check-*.sh scripts/test-*.sh; do bash "$s" >/dev/null 2>&1 && echo "ok   $s" || echo "FAIL $s"; done' | tee "$S/scripts-mise.txt"
  for p in argocd/bootstrap argocd/profiles/k3d; do mise exec -- kustomize build "$p" >/dev/null && echo "ok kustomize $p"; done
  mise exec -- bash scripts/check-features-overlays.sh --against origin/master
  mise exec -- npx commitlint --from origin/master --to HEAD
  ```
  Expect the same ok/FAIL set as `devbox run --` on `origin/master` (a
  pre-existing FAIL is recorded, not fixed).
- [ ] **1.18** Leftovers after T1: `git grep -il devbox -- . ':!docs/decisions' ':!docs/superpowers' ':!CHANGELOG.md'`
  prints exactly: `.devcontainer/{Dockerfile,README.md,devcontainer-lock.json,devcontainer.build.json,post-create.sh}`,
  `.dockerignore`, `.envrc`, `.gitignore`,
  `.github/workflows/{build-gha-runner-image.yml,devcontainer-build-and-push.yml,devcontainer-prebuild.yml}`,
  `argocd/platform/gha-runner-scale-set/values.yaml`, `devbox.json`,
  `devbox.lock`, `images/gha-runner/{Dockerfile,README.md,smoke.sh}`,
  `scripts/check-terraform-module.sh` (18 files).
- [ ] **1.19** Commit (subject above), push on its own
  (`git push -u origin feat/adr-051-mise-replaces-devbox`), then open the
  draft PR: `gh pr create --draft --base master --title "feat(tooling)!: replace Devbox with mise for pinned tools (ADR-051)"`
  with the body skeleton from T5 (filled in as the work lands). Link the PR in the thread.
- [ ] **1.20** `gh pr checks --watch`: `homepage-checks`, `helm-charts`,
  `sops-config`, `secrets-checks`, `terraform-module`,
  `conventional-commits` green. Red → fix with a normal commit (R2: add
  `MISE_DATA_DIR` to the `env -i` list; R3: `MISE_TRUSTED_CONFIG_PATHS`).
  Do not start T2 on red.

**T1 acceptance:** `mise.toml` diff against the ADR block is empty;
`mise lock --check` passes; parity table matches; 1.18 list exact; six
checks green on the T1 commit; `git diff origin/master -- devbox.json` empty.

## T2 — `build(images): drop Nix and Devbox from devcontainer and runner images (ADR-051)`

### 2a. Devcontainer

- [ ] **2.1** `.devcontainer/Dockerfile` (spec): delete the `/etc/nix`
  RUN, the Nix install RUN, `ENV PATH=…nix-profile…`, `DEVBOX_NO_PROMPT`,
  the direnv RUN, `DIRENV_VERSION`, `JUST_VERSION`, `GH_VERSION`; the eget
  RUN keeps only `starship` (D3); last `ENV PATH` →
  `ENV PATH="/home/node/.local/share/mise/shims:${PATH}"` with comment
  "mise shims for non-interactive shells; filled by post-create `mise install`".
- [ ] **2.2** `devcontainer.build.json`: remove the Devbox Feature; mise
  Feature → `{ "version": "2026.12.6" }` (check the Feature accepts the bare
  version; if it needs `v2026.12.6`, use that and say so).
- [ ] **2.3** `devcontainer.json`: drop `pinage404.nix-extension-pack`,
  `DIRENV_LOG_FORMAT`, `DIRENV_SKIP_WORKDIR_CHECK`.
- [ ] **2.4** `post-create.sh`: remove `DEVCONTAINER_DIR` if unused, the
  repair call, the direnv block, the Devbox branch; after the `.env` seed:
  ```bash
  echo "Installing the mise toolchain..."
  mise trust --yes mise.toml
  mise install --locked
  ```
  Next-steps text: "`mise exec -- just k3d-up`".
- [ ] **2.5** `git rm .devcontainer/repair-nix-profile.sh`.
- [ ] **2.6** `devcontainer-lock.json`: delete only the
  `ghcr.io/vymarkov/devcontainer-features/devbox:1` object (D4); `jq .`
  parses.
- [ ] **2.7** `.devcontainer/README.md`: replace "Devbox" tool list and the
  `## Devbox` section (incl. "Bumping Devbox", the launcher note, "Devbox
  tools not available") with a short `## mise` section: Feature + pin,
  `post-create.sh` runs `mise install --locked`, tools under
  `~/.local/share/mise` (persistent volume), shims on `PATH`, bump = edit
  `mise.toml` then `mise lock --platform linux-x64,linux-arm64,macos-arm64`;
  troubleshooting: `mise install`, `mise doctor`. Drop the k9s/kubectx lines.

### 2b. ARC runner image

- [ ] **2.8** `images/gha-runner/Dockerfile` per the spec snippet: header
  "official actions-runner + mise (root mise.lock) + eget + DevPod"; remove
  Nix/Devbox RUNs, `DEVBOX_PROJECT_ROOT`, `NIX_*` `ENV`, the Devbox `COPY`;
  keep `xz-utils`, eget, DevPod, the smoke `COPY`/`chmod`.
- [ ] **2.9** `images/gha-runner/smoke.sh`: `devbox version` →
  `mise --version`; comment "must match root mise.toml"; add
  `(cd /tmp && terraform version | grep -F '1.15.0')`.
- [ ] **2.10** `images/gha-runner/README.md`: "with mise (root `mise.toml` /
  `mise.lock`)".
- [ ] **2.11** `.dockerignore`: `!devbox.json`/`!devbox.lock` and their
  comment → `# Runner image bake (images/gha-runner COPY).` + `!mise.toml`
  + `!mise.lock`.
- [ ] **2.12** `argocd/platform/gha-runner-scale-set/values.yaml` L19
  comment "(Devbox/DevPod/eget)" → "(mise/DevPod/eget)". **No digest change**
  (D2).

### 2c. Image workflows

- [ ] **2.13** `build-gha-runner-image.yml`: L1 comment "— mise + eget +
  DevPod"; L6 "(Nix bake)" → "(image bake)"; both path lists `devbox.json`,
  `devbox.lock` → `mise.toml`, `mise.lock`. `free-disk-space` stays.
- [ ] **2.14** `devcontainer-build-and-push.yml` and
  `devcontainer-prebuild.yml`: in "Diagnose DinD MTU and GitHub release
  TLS" delete the `asset=…devbox_0.13.6…` line and the two curl blocks that
  use it; rename the step "Diagnose DinD MTU". Comments "Nix/devbox bake" →
  "image bake". `free-disk-space` steps stay.

### 2d. Local proof, commit, push

- [ ] **2.15** Runner image (ADR test plan 6, local half):
  ```bash
  docker build -f images/gha-runner/Dockerfile -t k8s-homelab/actions-runner:adr051 .
  docker run --rm --entrypoint gha-runner-smoke k8s-homelab/actions-runner:adr051   # "smoke ok"
  docker image ls k8s-homelab/actions-runner   # record size; compare with ghcr …/actions-runner:master
  ```
- [ ] **2.16** Devcontainer (ADR test plan 5): build with the frozen lock,
  then run post-create and a tool:
  ```bash
  npx @devcontainers/cli build --workspace-folder . --config .devcontainer/devcontainer.build.json \
    --experimental-frozen-lockfile --image-name k8s-homelab/devcontainer:adr051
  ```
  Then `devpod up` (or `devcontainer up`) from the branch with that image and
  `devpod ssh <ws> --command 'cd /workspaces/<ws> && mise exec -- terraform version'`
  → `1.15.0`. Record image size before (`ghcr.io/vymarkov/k8s-homelab/devcontainer:master`)
  and after. If the frozen lock fails, the lock edit is wrong: fix it, do not
  regenerate (D4).
- [ ] **2.17** Leftovers after T2: same command as 1.18 prints exactly
  `.envrc`, `.gitignore`, `devbox.json`, `devbox.lock`,
  `scripts/check-terraform-module.sh`.
- [ ] **2.18** Commit, push on its own; `gh pr checks --watch`:
  `build-gha-runner-image` (build + smoke), `devcontainer-build-and-push`,
  `devcontainer-prebuild` (both arches) green, plus the six T1 checks.

**T2 acceptance:** no `nix`/`devbox` string in `.devcontainer/` or
`images/gha-runner/` (`grep -rilwE 'nix|devbox' .devcontainer images/gha-runner` → nothing); smoke ok locally and in CI; frozen-lock
devcontainer build ok; `values.yaml` diff is the one comment line.

## T3 — `chore(tooling): remove devbox.json, devbox.lock and .envrc (ADR-051)`

- [ ] **3.1** `git rm devbox.json devbox.lock .envrc` (D8: `.envrc` is the
  "Devbox hooks" of the ADR Rollout and issue #195).
- [ ] **3.2** `.gitignore`: remove `# Devbox local state` and `.devbox/`.
- [ ] **3.3** `scripts/check-terraform-module.sh` L30: remove
  `--exclude-dir=.devbox`; run `bash scripts/test-check-terraform-module.sh && bash scripts/check-terraform-module.sh`.
- [ ] **3.4** Leftovers (ADR test plan 9, D1):
  ```bash
  git grep -il devbox | grep -vE '^(docs/decisions/|docs/superpowers/|CHANGELOG\.md$)'
  ```
  → no output now; after T4 only `docs/rollouts/ADR-051-mise-replaces-devbox.md`.
- [ ] **3.5** Re-run 1.17 (all scripts) — same result.
- [ ] **3.6** Commit, push on its own; CI green.

**T3 acceptance:** 3.4 prints nothing; `ls devbox.* .envrc` fails; CI green.

## T4 — Sandbox proof (ADR test plan 2–8) and rollout note

Run on `homelab-sandbox-105` (`ssh homelab-sandbox-105.devpod`), following
`testing-app-changes`. `B=<scratch dir on the sandbox>`. Use a **scratch
clone of the branch** for items 2, 3 and 7; Terraform only in the **state
checkout** (skill step 2). Results go into one evidence comment (skill
step 7 shape).

- [ ] **4.1 Item 2 — toolchain parity.** In the scratch clone: mise ≥
  2026.12.0 (`mise --version`; else the T0.2 pinned binary); `mise trust
  --yes mise.toml && mise install --locked && mise lock --check`; the
  Expected-versions table under `mise exec --`. Paste the 15 lines.
- [ ] **4.2 Item 3 — repo scripts, mise vs Devbox.** In a worktree of
  `origin/master` on the sandbox: the skill step-1 loop with `devbox run --`
  → `$B/scripts-devbox.txt`; in the scratch clone: the same loop with
  `mise exec --` → `$B/scripts-mise.txt`; `diff` them (expect empty), plus
  the kustomize loop both ways. No `devbox` on the sandbox → "Not verified:
  diff — devbox missing", mise output still must be all `ok`.
- [ ] **4.3 Item 4 — k3d sandbox.** Skill steps 2–5 in the state checkout:
  - Check it: branch, clean, highest serial. On `master` without
    `mise.toml` → D6 form:
    `T="terraform@1.15.0 kubectl@1.33.3 helm@3.19.1 k3d@5.9.0 just@1.58.0 sops@3.11.0 age@1.3.1 yq@4.52.2 gh@2.92.0 docker-cli@27.4.1"`,
    commands as `mise exec $T -- <cmd>`.
  - R1 STOP check: `mise exec $T -- printenv KUBECONFIG KUBE_CONFIG_PATH`
    and `mise exec $T -- kubectl config current-context` → the k3d
    kubeconfig and `k3d-homelab-sandbox`; anything else → STOP, report.
  - Baseline (step 3), override → branch (step 4), `plan`: expect only
    `kubernetes_manifest.argocd_root` revision, plus the
    `cursor-self-hosted-agents` `start.sh` ConfigMap if that module is on
    (D5). Anything else, or any Ingress/Namespace/`ts-*` replace → STOP.
  - `apply`, hard-refresh root, wait Synced; `kubectl get applications -n argocd`
    vs baseline: no new non-Synced/Healthy app.
- [ ] **4.4 Item 5 — devcontainer.** T2.16 result (where it ran, image
  sizes, `terraform version` output).
- [ ] **4.5 Item 6 — runner image.** T2.15 local + the PR's
  `build-gha-runner-image` smoke log. "Not verified: job on `gha-runners` —
  image published only after merge (D2/D7)".
- [ ] **4.6 Item 7 — Cursor bootstrap.**
  `docker run --rm -v "$PWD:/workspace" -w /workspace -e HOME=/tmp/h ghcr.io/vymarkov/k8s-homelab/devcontainer:master bash .cursor/install.sh`
  → prints `install: running mise install`, exit 0 (dotfiles clone is part of
  it). If that image's mise is older than `min_version`, use the T2.16 image
  `k8s-homelab/devcontainer:adr051` and say so. `start.sh`: run only its mise block (it needs a real `GIT_PAT` for the
  rest; never mint or read a token for this):
  `sed -n '/^# Install the pinned toolchain/,/^fi$/p' terraform/modules/cursor-self-hosted-agents/start.sh > "$B/mise-block.sh"`
  then `WORKER_DIR=<scratch clone> bash "$B/mise-block.sh"` in the same
  image → "Running mise install...", exit 0. Full worker run = consumer
  rollout part 1.
- [ ] **4.7 Item 8 — CI.** Links to the green runs of `homepage-checks`,
  `helm-charts`, `sops-config`, `secrets-checks`, `terraform-module` on the
  head with mise-action; the job log shows yq 4.52.2 / Go 1.24.13 in use
  (e.g. a `mise ls` line). Runner: `RUNNER_LABEL=k3d-runner`, so mise-action
  on ARC `gha-runners` stays unproven (said so).
- [ ] **4.8 Rollout note** `docs/rollouts/ADR-051-mise-replaces-devbox.md`
  (`writing-an-adr` §5 sections: Scope, Prerequisites, Upgrade,
  Verification, Recovery), Upgrade = the ADR's four numbered parts:
  1. `cursor-self-hosted-agents`: re-apply from the consumer root module
     (`mise exec -- terraform -chdir=<deployment-root> plan/apply`, never
     `terraform/`), expect a ConfigMap change only; restart the worker so
     `start.sh` runs `mise install`; check its log.
  2. ARC runner image: after the post-merge publish, put the new
     `images/gha-runner` digest in the consumer runner values (owner:
     `homelab-infra`), let Argo CD sync; a job on the runner runs
     `terraform version` → 1.15.0.
  3. Contributors: install mise, `mise trust`, `mise install`, activated
     shell; `.env` loads through `[env] _.file`; remove a stale `.devbox/`;
     R1 warning (`KUBECONFIG` in `.env` wins); personal tools come from the
     owner's dotfiles.
  4. Pins kept outside this repo (e.g. a private `devbox.json` in
     `homelab-infra`) move the same way; unverified here (no access).
  Scope: target release **pending (vX.Y.Z)**; breaking: module `start.sh`
  and Devbox removal; downtime: none (runner pods roll on digest bump).
  Recovery: revert the PR restores Devbox files; rebuilt images keep mise
  until rebuilt; worker ConfigMap reverts on re-apply.
- [ ] **4.9** Commit `docs(rollouts): ADR-051 mise replaces Devbox consumer rollout`
  **without** the skip marker (it is the PR head); push on its own; leftovers
  check 3.4 prints only the rollout file; all checks green.
- [ ] **4.10** Post the evidence comment on the PR (skill step 7); every
  item 2–8 either verified with output or "Not verified: <item> — <reason>;
  waived by owner: no".

## T5 — PR description and handover

- [ ] **5.1** Summary + `Refs #195`; commit list T1–T4 with one line each.
- [ ] **5.2** **Version drift**: CI now runs yq 4.52.2 (was 4.45.4) and Go
  1.24.13 (was `go.mod` 1.24.4 / `"1.24"`); green checks are the proof.
- [ ] **5.3** **Deviations** D1–D8 (spec table) and **Owner question** R1
  (options: a. comment out `KUBECONFIG`/`KUBE_CONFIG_PATH` in `.env.example`
  — recommended; b. absolute paths in `.env`; c. drop `_.file`). The PR
  implements none of them until the owner answers.
- [ ] **5.4** **Owner adds to the dotfiles repo** (nothing here installs
  them): nvim flake `github:vymarkov/nvim/de6eed84a03a1640f8de47ef62852235f6fe5330`,
  zellij 0.44.1, lazygit 0.64.1, GitHub Copilot CLI 1.0.40 (mise `copilot`),
  cursor-cli (Nix snapshot `0-unstable-2026-04-08`; no mise equivalent),
  opencode 1.18.21, httpie 3.2.4, git-open 3.1.0, bat 0.26.1, k9s 0.50.18,
  kubectx 0.9.5. Dropped as unused: postgresql 16, util-linux 2.42.2.
- [ ] **5.5** **Rollout plan** section linking
  `docs/rollouts/ADR-051-mise-replaces-devbox.md` with a 4-line consumer
  summary (writing-an-adr §5 merge-readiness artifact).
- [ ] **5.6** **After merge** (not in this PR): (1) publish runs on `master`;
  follow-up PR bumps both runner image digests in `values.yaml` (owner
  approval); (2) sandbox Argo root back to `master` (skill step 8, D6 form if
  the state checkout has no `mise.toml`); (3) owner's agent memory rule
  `devbox-shell-enabled-check` → the mise shell-check rule (outside the repo);
  (4) release asset for the rollout note when the release is cut.
- [ ] **5.7** `gh pr ready` only when every check on the head is green and
  the evidence comment is posted. Then `STATUS:` to the coordinator; no merge.

## Acceptance criteria (verbatim-checkable)

Per commit:

| Commit | Check | Expected |
| --- | --- | --- |
| T1 | `diff <(sed -n '/^```toml$/,/^```$/p' docs/decisions/ADR-051-mise-replaces-devbox.md \| sed '1d;$d') mise.toml` | empty |
| T1 | `mise lock --check` | exit 0 |
| T1 | 1.18 leftovers command | the 18 listed files, nothing else |
| T1 | `git diff origin/master -- devbox.json devbox.lock` | empty |
| T1 | `grep -l 'jdx/mise-action@138657d3802327733c2c415677eb495ff96a46ca' .github/workflows/*` | the 5 check workflows |
| T1 | `grep -lE 'setup-go\|setup-terraform\|setup-helm\|go install' .github/workflows/{homepage-checks,helm-charts,sops-config,secrets-checks}.y*ml` | nothing |
| T2 | 2.17 leftovers command | `.envrc`, `.gitignore`, `devbox.json`, `devbox.lock`, `scripts/check-terraform-module.sh` |
| T2 | `docker run --rm --entrypoint gha-runner-smoke …:adr051` | ends `smoke ok` |
| T2 | `git diff origin/master -- argocd/platform/gha-runner-scale-set/values.yaml \| grep -c '^[-+][^-+]'` | 2 (one comment line) |
| T3 | `ls devbox.json devbox.lock .envrc` | all "No such file" |
| T3/T4 | `git grep -il devbox \| grep -vE '^(docs/decisions/\|docs/superpowers/\|CHANGELOG\.md$\|docs/rollouts/ADR-051-mise-replaces-devbox\.md$)'` | no output |

Whole PR:

- [ ] Head commit CI green: `homepage-checks`, `helm-charts`, `sops-config`,
  `secrets-checks`, `terraform-module`, `conventional-commits`; plus
  `build-gha-runner-image`, `devcontainer-build-and-push`,
  `devcontainer-prebuild` triggered by the PR.
- [ ] `git log --format=%s origin/master..HEAD -1 | grep -c 'skip ci'` → 0.
- [ ] PR was opened with `--draft`; `gh pr ready` ran only after green.
- [ ] Evidence comment covers ADR test plan items 2–8 (verified or "Not
  verified: … — reason").
- [ ] PR description has: drift callout, D1–D8, R1 question, dotfiles list,
  rollout plan section, after-merge list.
- [ ] `docs/rollouts/ADR-051-mise-replaces-devbox.md` exists with the five
  §5 sections and the four numbered upgrade parts.
- [ ] No ADR, `docs/superpowers/` history (other than this plan and spec) or
  `CHANGELOG.md` change: `git diff --name-only origin/master...HEAD | grep -E '^(docs/decisions/|CHANGELOG)'` → nothing.
