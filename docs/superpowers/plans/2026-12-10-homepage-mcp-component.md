# Homepage MCP component (ADR-050) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans
> to implement this plan task by task. Repo skills that apply:
> `testing-app-changes`, `changing-app-secrets` (sandbox SopsSecret only),
> `committing-and-pushing`, `writing-an-adr` §5 (rollout plan). Steps use
> checkbox (`- [ ]`) syntax for tracking.

**Goal:** an off-by-default kustomize Component
`argocd/apps/homepage/components/mcp/` that turns on Homepage's read-only
MCP server for a consumer that includes it; base output byte-identical; CI
builds base and base+component; proven on the k3d sandbox through a remote
consumer overlay.

**Architecture:** `kind: Component` with one strategic-merge patch on
Deployment `homepage` (2 env entries, full Reloader lists). Not listed in the
base `kustomization.yaml`. Consumer adds one `components:` URL plus its own
SopsSecret `homepage-mcp`.

**Tech stack:** kustomize v5.7.0 (CI and Argo repo-server), yq v4, bash,
Argo CD ApplicationSet (`argocd_app_source_overrides`), SOPS operator,
Stakater Reloader, k3d `homelab-sandbox` on DevPod `homelab-sandbox-105`.

**Spec:** [2026-12-10-homepage-mcp-component-design.md](../specs/2026-12-10-homepage-mcp-component-design.md).
**Decision record:** [ADR-050](../../decisions/ADR-050-homepage-mcp-consumer-opt-in.md)
(Decision items 1, 2 and the C2 CI line; item 3 is a separate PR).

## Global constraints

- **One PR**, branch `feat/adr-050-homepage-mcp-component`; tasks T1 → T3 are
  its commits after this plan commit. Not merged without the owner's
  approval. This planning step does not push; the coordinator pushes and
  opens the PR.
- **No secret material in the PR** (ADR-005/034): no `homepage-mcp`
  Secret, SopsSecret, `.yaml.example`, or token. Never print a token: key
  names, lengths and sha256 prefixes only.
- **Never set `HOMEPAGE_MCP_ALLOW_WRITE`** anywhere (Decision item 2).
- Do **not** edit `argocd/apps/homepage/deployment.yaml`, the base
  `kustomization.yaml`, or the base annotation assertion
  (`== "homepage-oidc"`) in `check-homepage-manifests.sh` — item 3 owns those.
- No Terraform, features rows, Ingress, OIDC, DB, image or Reloader changes.
- Sandbox: **only** `homelab-sandbox-105` (SSH `homelab-sandbox-105.devpod`).
  The coordinator holds the lease: do **not** claim or release leases; never
  touch `homelab-sandbox-104`. Never recreate k3d, delete an Ingress, or
  `kubectl patch/edit` the `root` Application.
- Commits: Conventional Commits, scope `homepage` (rollout doc: `docs`
  scope `rollouts`), header ≤ 100 chars. The PR changes more than docs, so
  its head goes to review only on a commit whose CI ran and passed
  (`committing-and-pushing`).
- On GitHub write "owner", never the owner's name.

| Pinned | Value |
| --- | --- |
| Component dir | `argocd/apps/homepage/components/mcp/` (`kustomization.yaml`, `deployment-patch.yaml`) |
| Secret contract | Secret `homepage-mcp`, key `HOMEPAGE_MCP_TOKEN`, ≥ 32 chars, consumer-owned |
| Reloader (component) | `secret…/reload: "homepage-auth,homepage-oidc,homepage-mcp"`, `configmap…/reload: "homepage,homepage-public"` |
| Image | unchanged `ghcr.io/gethomepage/homepage:v2.4.0` |
| Sandbox test branch | `test/adr-050-sandbox` (throwaway, never merged, deleted after T2) |
| Sandbox overlay path | `test/homepage-mcp-overlay/` on that branch |

## Review focus

1. The component changes **only** the two env entries and the two
   annotations (isolation diff in the check script).
2. Reloader lists equal what the rendered pod reads (coverage check), so a
   later base change cannot silently drop a reload.
3. Base output byte-identical to `master`; the live sandbox `app-homepage`
   does not roll when root moves to the branch.
4. Remote `components:` URL works through Argo CD's kustomize on a private
   repo (ADR step 1, repeated on this branch).

---

## T0 — Preflight (no repo changes)

- [ ] **0.1** `git fetch origin && git log -1 origin/master` — branch is based
  on `5d57721` or later; ADR-050 status Accepted on it.
- [ ] **0.2** `devbox run -- kustomize version` → v5.x; `devbox run -- yq --version` → v4.
- [ ] **0.3** Read `origin/test/adr-050-remote:argocd/apps/homepage/components/mcp/*`
  (the files proven in the ADR acceptance run); T1 starts from them.

## T1 — `feat(homepage): opt-in MCP kustomize component (ADR-050)`

**Files:**
- Modify: `scripts/check-homepage-manifests.sh`
- Create: `argocd/apps/homepage/components/mcp/kustomization.yaml`
- Create: `argocd/apps/homepage/components/mcp/deployment-patch.yaml`

### 1a. Tests first (red)

- [ ] Replace the nested-YAML guard (currently fails on any
  `find "$dir" -mindepth 2 -name '*.yaml'`) with an exact allowlist:

  ```bash
  nested=$(cd "$dir" && find . -mindepth 2 -name '*.yaml' | sort)
  expected=$'./components/mcp/deployment-patch.yaml\n./components/mcp/kustomization.yaml'
  if [ "$nested" != "$expected" ]; then
    echo "nested yaml under $dir must be exactly components/mcp/{kustomization,deployment-patch}.yaml" >&2
    printf '%s\n' "$nested" >&2; exit 1
  fi
  ```

- [ ] Append an `# ADR-050: optional MCP component` block before `echo "ok"`:

  ```bash
  comp=$dir/components/mcp
  # Off by default: the base never lists the component.
  yq -e 'has("components") | not' "$dir/kustomization.yaml" >/dev/null
  if grep -nE '^[^#]*components/' "$dir/kustomization.yaml"; then
    echo "base kustomization must not reference components/" >&2; exit 1
  fi
  yq -e '.apiVersion == "kustomize.config.k8s.io/v1alpha1" and .kind == "Component"' "$comp/kustomization.yaml" >/dev/null
  if grep -rn 'HOMEPAGE_MCP_ALLOW_WRITE' "$dir"; then
    echo "MCP is read-only (ADR-050): HOMEPAGE_MCP_ALLOW_WRITE is forbidden" >&2; exit 1
  fi

  tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
  kustomize build "$dir" > "$tmp/base.yaml"
  if grep -n 'HOMEPAGE_MCP' "$tmp/base.yaml"; then
    echo "base output must not enable MCP" >&2; exit 1
  fi
  mkdir "$tmp/overlay"
  # kustomize v5 rejects absolute paths ("new root cannot be absolute");
  # relative paths out of $TMPDIR work (checked 2026-12-10, kustomize v5).
  rel() { realpath --relative-to="$tmp/overlay" "$root/$1"; }
  cat > "$tmp/overlay/kustomization.yaml" <<EOF
  apiVersion: kustomize.config.k8s.io/v1beta1
  kind: Kustomization
  resources: ["$(rel "$dir")"]
  components: ["$(rel "$comp")"]
  EOF
  kustomize build "$tmp/overlay" > "$tmp/mcp.yaml"
  ```

- [ ] Assertions on `$tmp/mcp.yaml` (exact yq form is the implementer's;
  each failure prints a one-line reason to stderr and exits 1):
  - `d='select(.kind == "Deployment" and .metadata.name == "homepage")'`,
    container `homepage`:
    - `HOMEPAGE_MCP_ENABLED` has `.value == "true"`;
    - `HOMEPAGE_MCP_TOKEN` has `.valueFrom.secretKeyRef.name == "homepage-mcp"`,
      `.key == "HOMEPAGE_MCP_TOKEN"`, `(.optional // false) == false`, no `.value`;
    - sorted `HOMEPAGE_MCP_*` env names == `HOMEPAGE_MCP_ENABLED,HOMEPAGE_MCP_TOKEN`.
  - Objects: `yq -r '.kind + "/" + .metadata.name' | sort` identical for
    `base.yaml` and `mcp.yaml` (no Secret/SopsSecret `homepage-mcp`, nothing added).
  - **Reloader coverage (ADR-015):** the sorted set from
    `secret.reloader.stakater.com/reload` (split on `,`) equals the sorted
    set of Secret names the pod template reads: `containers[]` and
    `initContainers[]` `env[].valueFrom.secretKeyRef.name`,
    `envFrom[].secretRef.name`, `volumes[].secret.secretName`,
    `volumes[].projected.sources[].secret.name`. Same for
    `configmap.reloader.stakater.com/reload` vs `configMapKeyRef.name`,
    `envFrom[].configMapRef.name`, `volumes[].configMap.name`,
    `projected…configMap.name`. Expected today:
    `homepage-auth,homepage-mcp,homepage-oidc` / `homepage,homepage-public`.
  - **Isolation:** take the base Deployment's `.metadata.annotations` from
    `base.yaml` (`yq -o=json`), set them on the composed Deployment, delete
    its `HOMEPAGE_MCP_*` env entries, normalise **both** files through the
    same `yq '.'` and `diff -u` → must be empty. (Reading the base
    annotations keeps this valid after the item-3 PR.)

- [ ] Run `devbox run -- bash scripts/check-homepage-manifests.sh` → **fails**
  (component files missing; nested guard / Component check). Record the
  failing line.

### 1b. Component (green)

- [ ] `argocd/apps/homepage/components/mcp/kustomization.yaml`:

  ```yaml
  # ADR-050: opt-in Homepage MCP server (/api/mcp, read-only). Off by default:
  # argocd/apps/homepage/kustomization.yaml does not list this component.
  # A consumer opts in from its own overlay, with the SAME ref as the base:
  #   components:
  #     - https://github.com/vymarkov/k8s-homelab//argocd/apps/homepage/components/mcp?ref=<tag>
  # and its own SopsSecret: Secret homepage-mcp, key HOMEPAGE_MCP_TOKEN
  # (>= 32 characters; ADR-005). Name and key are a public contract.
  # Requires a healthy homepage-oidc Secret (else /api/mcp answers 500).
  # Never add HOMEPAGE_MCP_ALLOW_WRITE: config is read-only Git (ADR-033).
  # The Reloader lists replace the base value, so they name EVERY Secret and
  # ConfigMap the pod reads (ADR-015; scripts/check-homepage-manifests.sh).
  apiVersion: kustomize.config.k8s.io/v1alpha1
  kind: Component
  patches:
    - path: deployment-patch.yaml
      target:
        kind: Deployment
        name: homepage
  ```

- [ ] `argocd/apps/homepage/components/mcp/deployment-patch.yaml`:

  ```yaml
  apiVersion: apps/v1
  kind: Deployment
  metadata:
    name: homepage
    namespace: homepage
    annotations:
      secret.reloader.stakater.com/reload: "homepage-auth,homepage-oidc,homepage-mcp"
      configmap.reloader.stakater.com/reload: "homepage,homepage-public"
  spec:
    template:
      spec:
        containers:
          - name: homepage
            env:
              - name: HOMEPAGE_MCP_ENABLED
                value: "true"
              - name: HOMEPAGE_MCP_TOKEN
                valueFrom:
                  secretKeyRef:
                    name: homepage-mcp
                    key: HOMEPAGE_MCP_TOKEN
  ```

- [ ] `devbox run -- bash scripts/check-homepage-manifests.sh` → `ok`.

### 1c. Mutation checks (manual, not committed; record pass/fail in the PR)

Each mutation, applied alone to a scratch copy or reverted right after, must
make the script **fail**:

| # | Mutation | Guard that must fire |
| --- | --- | --- |
| M1 | drop `homepage-mcp` from the secret annotation | coverage |
| M2 | drop `homepage-public` from the configmap annotation | coverage |
| M3 | add `optional: true` to the token ref | token ref |
| M4 | add env `HOMEPAGE_MCP_ALLOW_WRITE: "true"` to the patch | read-only grep / env names |
| M5 | add `components: [components/mcp]` to the base kustomization | off-by-default |
| M6 | add `replicas: 2` to the patch | isolation diff |
| M7 | add `components/mcp/secret.yaml` | nested allowlist |
| M8 | add a base env `secretKeyRef` to a new Secret `x` | coverage |

### 1d. Static checks and byte-identity

- [ ] `testing-app-changes` §1 loop over `scripts/check-*.sh scripts/test-*.sh`
  and `kustomize build argocd/bootstrap argocd/profiles/k3d` → all ok.
- [ ] Base byte-identical to `master`:

  ```bash
  S=$(mktemp -d); git archive origin/master argocd/apps/homepage | tar -x -C "$S"
  diff <(devbox run -- kustomize build "$S/argocd/apps/homepage") \
       <(devbox run -- kustomize build argocd/apps/homepage) && echo BASE-BYTE-IDENTICAL
  rm -rf "$S"
  ```

- [ ] `git diff --stat origin/master` lists only the three T1 files (+ this
  plan/spec). Commit T1 (no `[skip ci]`).

## T2 — Sandbox proof on `homelab-sandbox-105` (ADR test plan 1–7)

Follow `testing-app-changes` steps 2–7. All cluster commands run over
`ssh homelab-sandbox-105.devpod` in the **state checkout** after
`eval "$(just k3d-env)"`. `B` = scratch dir on the sandbox. Prerequisite:
the coordinator has pushed `feat/adr-050-homepage-mcp-component` (T1 head).

### 2.0 Preflight and baseline (read-only)

- [ ] `testing-app-changes` §2: cluster `homelab-sandbox` running; state
  checkout (highest serial); `ENV` from the Homepage Ingress host; root
  `targetRevision` is `master` — otherwise **stop** and tell the coordinator.
- [ ] §3 baseline into `$B`, plus:
  - `kubectl -n homepage get deploy homepage -o jsonpath='{.metadata.generation} {.metadata.annotations}{"\n"}'` → `$B/deploy.txt`;
  - env names only: `… -o jsonpath='{.spec.template.spec.containers[0].env[*].name}'`;
  - `homepage-oidc` has keys `client_id` and `client_secret` (key names only:
    `kubectl -n homepage get secret homepage-oidc -o go-template='{{range $k,$v := .data}}{{$k}} {{end}}'`). Missing → **stop** (MCP would 500).
  - Reloader pod Running; Argo repo-server kustomize version
    (`kubectl -n argocd exec deploy/argocd-repo-server -- kustomize version`).
  - `H=$(kubectl -n homepage get cm homepage-public -o jsonpath='{.data.HOMEPAGE_ALLOWED_HOST}')`.
- [ ] Port-forward helper used below:
  `kubectl -n homepage port-forward svc/homepage 13000:3000 &`;
  `mcp() { curl -s -o "$B/body" -w '%{http_code}' -H "Host: $H" "$@" http://127.0.0.1:13000/api/mcp; }`.
  Restart the port-forward after every pod roll.

### 2.1 ADR step 2 — base only, root on the branch

- [ ] `examples/complete/argocd_code_revision_override.tf`:
  `module "k8s" { argocd_code_revision = "feat/adr-050-homepage-mcp-component" }`;
  grep every `*_override.tf` / `*.auto.tfvars` per §4 — all agree.
- [ ] §5 plan → exactly `1 to change` (`kubernetes_manifest.argocd_root`);
  anything else → **stop**. Apply, hard-refresh root, wait Synced.
- [ ] `app-homepage` `.status.sync.revision` == `git rev-parse origin/feat/adr-050-homepage-mcp-component`, Synced/Healthy.
- [ ] Deployment generation and annotations == `$B/deploy.txt` (no roll);
  no `HOMEPAGE_MCP_*` env.
- [ ] `mcp -X POST` → `404`.

### 2.2 Test branch and overlay (never merged)

- [ ] From the T1 head: `git switch -c test/adr-050-sandbox`. Add
  `test/homepage-mcp-overlay/`:
  - `kustomization.yaml`: `resources:` remote base
    `https://github.com/vymarkov/k8s-homelab//argocd/apps/homepage?ref=feat/adr-050-homepage-mcp-component`
    and `sopssecret-homepage-mcp.enc.yaml`; `components:` the remote
    `…//argocd/apps/homepage/components/mcp?ref=feat/adr-050-homepage-mcp-component`;
    `patches:` `services-patch.yaml` (ConfigMap `homepage`) and
    `env-patch.yaml` (Deployment `homepage`). Keep the base
    `homepage-auth` SopsSecret (the sandbox has the SOPS operator).
  - `services-patch.yaml` / `env-patch.yaml`: as on
    `origin/test/adr-050-remote` (`{{HOMEPAGE_VAR_TEST}}` in `services.yaml`,
    `HOMEPAGE_VAR_TEST: adr050-secret-marker-value`).
  - `sopssecret-homepage-mcp.enc.yaml`: SopsSecret `homepage-mcp`,
    namespace `homepage`, annotations `argocd.argoproj.io/sync-wave: "-1"`,
    `argocd.argoproj.io/sync-options: Replace=true`, `secretTemplates[0]`
    `homepage-mcp` / `stringData.HOMEPAGE_MCP_TOKEN`. Token:
    `openssl rand -base64 32` into a `0600` file in `$B`, never echoed.
    `.sops.yaml` rules do not match `test/`, so encrypt explicitly:
    `sops encrypt --age "$(yq '.creation_rules[1].age' .sops.yaml)" --encrypted-regex '^(data|stringData)$' --input-type yaml --output-type yaml <plain> > sopssecret-homepage-mcp.enc.yaml`;
    shred the plaintext; `grep -c 'ENC\[AES256_GCM'` ≥ 1.
- [ ] `devbox run -- kustomize build test/homepage-mcp-overlay` (after the
  branches are pushed) shows both env entries, both annotations, the
  SopsSecret, the services patch; no `HOMEPAGE_MCP_ALLOW_WRITE`.
- [ ] Push `test/adr-050-sandbox` (a test branch, not a PR).

### 2.3 ADR step 1 — remote component through Argo CD

- [ ] `examples/complete/homepage_mcp_source_override.tf` (gitignored):

  ```hcl
  module "k8s" {
    argocd_app_source_overrides = {
      "app-homepage" = {
        repo_url = "https://github.com/vymarkov/k8s-homelab.git"
        revision = "test/adr-050-sandbox"
        path     = "test/homepage-mcp-overlay"
      }
    }
  }
  ```

- [ ] Plan → only root changes (ApplicationSet patch); apply; refresh.
- [ ] `app-homepage` Synced/Healthy at the test-branch SHA, no
  `ComparisonError`; record the repo-server kustomize version. A
  `repository not found` / kustomize error → **stop**, report (ADR falls
  back to B; no new repo credential without the owner).
- [ ] Live Deployment: both env entries, `HOMEPAGE_MCP_TOKEN` from
  `homepage-mcp`, both annotations exactly as pinned; Secret
  `homepage-mcp` exists with key `HOMEPAGE_MCP_TOKEN` (length only).

### 2.4 ADR step 3 — auth, method, host

- [ ] `T=$(cat "$B/token")` (never printed). With `-H 'Content-Type: application/json'`:
  - `mcp -X POST -d '{}'` (no token) → `401`;
  - `mcp -X GET` → `405`;
  - `mcp -X POST -H "Authorization: Bearer $T" -d '{"jsonrpc":"2.0","id":1,"method":"tools/list"}'` → `200`, body lists `read_config_file`;
  - `tools/call` `write_config_file` with the token → body contains "Writing is disabled";
  - same `tools/list` call without the `Host: $H` header (Host `127.0.0.1:13000`) → `400`.

### 2.5 ADR step 7 — placeholders

- [ ] `tools/call` `read_config_file` `{"name":"services.yaml"}` → body
  contains `{{HOMEPAGE_VAR_TEST}}` and **not** `adr050-secret-marker-value`.

### 2.6 ADR step 6 — rotation and ConfigMap reload

- [ ] New token (same method), re-encrypt, commit, push the test branch;
  Argo syncs; Secret `homepage-mcp` **UID unchanged** vs before, data
  sha256 prefix changed; Reloader rolls the pod
  (`reloader.stakater.com/last-reloaded-from` names `homepage-mcp`; new pod
  start > Secret update). Old token → `401`, new → `200`.
- [ ] Change the marker text in `services-patch.yaml`, push; Reloader rolls
  the pod (last-reloaded-from names ConfigMap `homepage`);
  `read_config_file` shows the new marker.

### 2.7 ADR step 5 — token shorter than 32 characters

- [ ] Set the token to a 16-character value, push; after the roll any
  `POST` → `500`; `kubectl -n homepage logs deploy/homepage` has the
  token-length error line (quote the line without the token). Restore a
  44-character token, push, `tools/list` → `200`.

### 2.8 ADR step 4 — component without the Secret

- [ ] Remove `sopssecret-homepage-mcp.enc.yaml` from the overlay
  `resources:` **and** change `HOMEPAGE_VAR_TEST` in `env-patch.yaml` in the
  same commit (forces a new ReplicaSet), push. Argo prunes the SopsSecret →
  Secret `homepage-mcp` gone. New pod `CreateContainerConfigError`
  (`secret "homepage-mcp" not found`); old ReplicaSet pod stays Ready and
  `/api/healthcheck` → `200`. `app-homepage` health is Progressing/Degraded —
  expected; record it.

### 2.9 Rollback drill and restore

- [ ] Delete `examples/complete/homepage_mcp_source_override.tf`; plan (root
  only), apply, refresh. `app-homepage` back on the feat branch base;
  Deployment rolls to the base spec (no `HOMEPAGE_MCP_*`, annotations ==
  `$B/deploy.txt`); pod Ready; `mcp -X POST` → `404`. Note whether any
  `homepage-mcp` Secret/SopsSecret remains (expect none).
- [ ] Nothing else moved: hosts list == `$B/hosts.txt`; apps diff vs
  `$B/apps.txt` only shows `app-homepage` revision.
- [ ] Delete the remote `test/adr-050-sandbox` branch and the token files
  in `$B`. Leave the root override on the feat branch until merge (the
  coordinator resets it in pipeline step 6 / `testing-app-changes` §8).

### 2.10 Evidence

- [ ] Post the `testing-app-changes` §7 comment on the PR: cluster
  `homelab-sandbox-105`, env, root → branch @ SHA, plan counts, one row per
  ADR step 1–7 plus rollback, repo-server kustomize version, mutation table
  M1–M8, `BASE-BYTE-IDENTICAL`. No tokens, no token prefixes.

## T3 — `docs(rollouts): ADR-050 homepage MCP component consumer rollout`

**Files:**
- Create: `docs/rollouts/ADR-050-homepage-mcp.md` (`writing-an-adr` §5
  sections: Scope, Prerequisites, Upgrade, Verification, Recovery), built
  from ADR-050 "Consumer rollout" and the T2 results. Target release stays
  "pending (vX.Y.Z)" until the tag exists. State: base `ref` and component
  `ref` must match; prerequisites (healthy `homepage-oidc`, SOPS operator
  key is a recipient, Argo read access to the module repo while it is
  private, credentials only as `{{HOMEPAGE_VAR_*}}`); no Terraform change.
- Modify: `docs/decisions/ADR-050-homepage-mcp-consumer-opt-in.md` — Status
  line points at the new implementation PR instead of closed PR #184; add the
  T2 results (steps 2, 4, 5 and the ConfigMap reload were "Not run" before).

- [ ] Commit. Head commit must get a CI run that passes before review
  (`committing-and-pushing`); the PR description gets a **Rollout plan**
  section linking the file.

## Acceptance criteria

1. `components/mcp/` exists with exactly the pinned env, token ref (not
   optional) and Reloader lists; no `HOMEPAGE_MCP_ALLOW_WRITE`; no Secret.
2. Base `kustomization.yaml` and `deployment.yaml` untouched;
   `kustomize build argocd/apps/homepage` byte-identical to `master`.
3. `check-homepage-manifests.sh` builds base and base+component, passes, and
   fails for every mutation M1–M8; `homepage-checks` CI green on the head.
4. Sandbox `homelab-sandbox-105`: ADR steps 1–7 PASS, rollback returns
   `404` with the base Deployment, nothing else moved; evidence comment
   posted.
5. `docs/rollouts/ADR-050-homepage-mcp.md` committed; PR description links it.
6. No token, plaintext or token hash in any commit of the PR; test branch
   deleted.

## Rollback

- **Before merge:** close the PR; on the sandbox delete the override files
  (2.9 and §8), apply; nothing else to undo.
- **After merge / release:** the component is inert unless a consumer lists
  it, so reverting the T1 commit is safe for every consumer that has not
  opted in. A consumer that opted in rolls back by removing its
  `components:` line and SopsSecret (or reverting its commit); `/api/mcp`
  returns `404`. Nothing to migrate.
