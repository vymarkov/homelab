# ADR-040 Consumer Overlay Values Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Let a consumer of this module layer its own Helm values file onto
named helm apps of the `homelab` ApplicationSet, from its own Git repo, with
the module naming no consumer.

**Architecture:** Terraform passes four optional inputs into the `root`
Application's kustomize patches: three string keys in the `homelab` git
generator `values`, plus a name-keyed `list` generator that marks listed apps
with `overlayValues: "true"`. The ApplicationSet `templatePatch` adds a third
`ref: overlay` source and a `$overlay/<path>/<name>.yaml` value file only for
marked helm apps. Everything else renders byte-identically.

**Tech Stack:** Terraform 1.15 (hashicorp/kubernetes), Argo CD v3.2.6
ApplicationSet go templates (sprig, `missingkey=error`), bash + yq + Go render
helper (`scripts/homepage-appset-render`), kustomize, k3d.

**Spec:** `docs/decisions/ADR-040-consumer-overlay-values.md`

## Global Constraints

- Module variables (all in `terraform/variables.tf`): `argocd_overlay_repo_url`
  string default `""`; `argocd_overlay_revision` string default `"HEAD"`;
  `argocd_overlay_path` string default `"overlay"`; `argocd_overlay_apps`
  `set(string)` default `[]`. All `nullable = false`.
- Validation: non-empty `argocd_overlay_apps` with empty
  `argocd_overlay_repo_url` is an error.
- Generator values keys: `overlayRepoUrl`, `overlayRevision`, `overlayPath`
  (Git defaults `""`, `HEAD`, `overlay`), always present in the Terraform
  `git/values` map.
- Element marker key: `overlayValues: "true"`. Ref name: `overlay`.
- Overlay file: `$overlay/<overlayPath>/<Application name>.yaml`, appended
  **after** all `$values/...` files. No `ignoreMissingValueFiles`.
- Credential Secret name `repo-overlay`, label
  `argocd.argoproj.io/secret-type: repository`, created only when
  `argocd_enabled`, `argocd_github_token` non-empty, overlay active, and overlay
  URL != `argocd_github_repo_url`.
- `examples/complete`: the same four variables, same defaults, passed through
  (owner-approved, off by default).
- No consumer URL, host or credential in `argocd/`, `terraform/` defaults or
  `examples/` defaults.
- No `[skip ci]` on the final push; commitlint header ≤ 100 chars.

## Review Focus

1. Overlay vars set, `argocd_overlay_apps` empty: every Application identical
   to today (Task 1 case `plain-vars`).
2. A directory app or a name that matches no app in `argocd_overlay_apps`:
   no change, no error (Task 1 case `directory-listed`; Task 4 live check).
3. Overlay repo URL equal to the code repo URL: no second Secret for the same
   URL (Task 2 condition; Task 4 plan shows no `repo-overlay`).
4. `argocd_overlay_revision = ""`: renders `HEAD`, like
   `argocd_code_revision` (Task 2 local `argocd_overlay_revision_effective`).
5. `argocd_overlay_path` with a leading or trailing `/`: no `//` in the value
   file path (Task 2 `trim(var.argocd_overlay_path, "/")`).

---

### Task 1: ApplicationSet template and Git defaults

**Files:**
- Modify: `argocd/bootstrap/applicationset.yaml` (generator `values` ~line 58–66; helm branch of `templatePatch` ~line 100–135; header comment ~line 25)
- Test: `scripts/check-homepage-appset.sh`, `scripts/check-argocd-code-repo.sh`

**Interfaces:**
- Produces: generator values keys `overlayRepoUrl`, `overlayRevision`,
  `overlayPath`; element key `overlayValues`; third source
  `{repoURL, targetRevision, ref: overlay}`. Task 2 fills these.

- [ ] **Step 1: Write failing render tests** in `scripts/check-homepage-appset.sh`
  - `gen_values` and the `render` yq default line also set
    `overlayRepoUrl: ""`, `overlayRevision: HEAD`, `overlayPath: overlay`
    (missing keys break `missingkey=error`).
  - Case `plain-vars`: item `app-plain` with `values.overlayRepoUrl:
    https://example.test/overlay.git`, no `overlayValues` →
    `diff -u plain.yaml plain-vars.yaml` is empty.
  - Case `listed`: `app-plain` + `overlayValues: "true"`,
    `values.overlayRepoUrl: https://example.test/overlay.git`,
    `overlayRevision: v1.2.3`, `overlayPath: overlay/prod` → asserts
    `(.spec.sources | length) == 3`;
    `.spec.sources[2] == {"repoURL":"https://example.test/overlay.git","targetRevision":"v1.2.3","ref":"overlay"}`;
    `.spec.sources[0].helm.valueFiles[-1] == "$overlay/overlay/prod/app-plain.yaml"`;
    `.spec.sources[0].helm.valueFiles[0] == "$values/argocd/apps/demo/values.yaml"`;
    `.spec.sources[0].helm | has("ignoreMissingValueFiles") | not`.
  - Case `listed-valuefiles`: like `listed` plus `valueFiles: [values-k3d.yaml]`
    → overlay file is last, after `$values/argocd/apps/demo/values-k3d.yaml`.
  - Case `listed-no-url`: `overlayValues: "true"`, `overlayRepoUrl: ""` →
    identical to `plain`.
  - Case `directory-listed`: the existing `directory` item plus
    `overlayValues: "true"` and an overlay URL → identical to `directory`.
  - In `scripts/check-argocd-code-repo.sh`: assert the Git defaults
    `.spec.generators[0].merge.generators[0].git.values | ((.overlayRepoUrl == "") and (.overlayRevision == "HEAD") and (.overlayPath == "overlay"))`.

- [ ] **Step 2: Run and confirm failure**

  Run: `devbox run -- ./scripts/check-homepage-appset.sh; devbox run -- ./scripts/check-argocd-code-repo.sh`
  Expected: `listed` assertions fail (two sources only); code-repo check fails on missing defaults.

- [ ] **Step 3: Implement**
  - Add the three keys to the first git generator `values` with the Git defaults.
  - In the helm branch compute
    `{{- $ov := and (hasKey . "overlayValues") (eq .overlayValues "true") (ne .values.overlayRepoUrl "") }}`
    once; under `valueFiles`, after the existing `range`, emit
    `- $overlay/{{ .values.overlayPath }}/{{ .name }}.yaml` when `$ov`; after the
    `ref: values` source, emit the third source when `$ov`. Values through
    `toJson` like the code-repo source.
  - One header comment line: ADR-040 overlay, opt-in per app.

- [ ] **Step 4: Run and confirm pass**

  Run: same as Step 2. Expected: both print `ok` / exit 0.

- [ ] **Step 5: Commit** — `feat(argocd): ADR-040 overlay values source for listed helm apps [skip ci]`

### Task 2: Terraform module inputs, patches and credential

**Files:**
- Modify: `terraform/variables.tf` (after `argocd_app_enable_overrides`, ~line 372)
- Modify: `terraform/argocd.tf` (locals ~line 68–123; Secret after `argocd_repo_homelab` ~line 338)
- Test: `scripts/check-argocd-code-repo.sh`

**Interfaces:**
- Consumes: Task 1 keys and marker.
- Produces: module inputs from Global Constraints; locals
  `argocd_overlay_active` (bool), `argocd_overlay_revision_effective`,
  `argocd_overlay_ops` (list of JSON6902 ops); resource
  `kubernetes_secret_v1.argocd_repo_overlay`.

- [ ] **Step 1: Write failing checks** in `scripts/check-argocd-code-repo.sh`
  - each of the four `variable "argocd_overlay_*"` blocks exists with the
    Global Constraints default (awk block + grep, same style as
    `argocd_code_revision`);
  - `argocd.tf` sets `overlayRepoUrl =`, `overlayRevision =`, `overlayPath =`
    and contains `overlayValues = "true"` and `argocd_overlay_ops`;
  - kustomize build: extend the existing `ops` loop's patch with one
    `op: add, path: /spec/generators/0/merge/generators/-` list generator
    `{name: app-x, overlayValues: "true"}` and assert the built ApplicationSet
    has 3 merge generators (catches a moved `merge` path).

- [ ] **Step 2: Run and confirm failure** — `devbox run -- ./scripts/check-argocd-code-repo.sh` fails on the first missing variable.

- [ ] **Step 3: Implement**
  - Variables per Global Constraints, descriptions citing ADR-040; validation
    on `argocd_overlay_apps` referencing `var.argocd_overlay_repo_url`
    (Terraform ≥ 1.9 cross-variable validation).
  - Locals: `argocd_overlay_active = length(var.argocd_overlay_apps) > 0 && var.argocd_overlay_repo_url != ""`;
    `argocd_overlay_revision_effective` falls back to `"HEAD"` on `""`;
    `argocd_overlay_ops` mirrors `argocd_app_enable_override_ops` with elements
    `{ name = n, overlayValues = "true" }` over `sort(tolist(...))`, `[]` when
    not active.
  - `git/values` `merge()` gains `overlayRepoUrl = var.argocd_overlay_repo_url`,
    `overlayRevision = local.argocd_overlay_revision_effective`,
    `overlayPath = trim(var.argocd_overlay_path, "/")`, unconditionally.
  - `concat(...)` gains `local.argocd_overlay_ops` last.
  - `kubernetes_secret_v1.argocd_repo_overlay` per Global Constraints, same
    `data` shape as `argocd_repo_homelab`, `depends_on = [helm_release.argocd]`.

- [ ] **Step 4: Run and confirm pass**

  Run: `devbox run -- ./scripts/check-argocd-code-repo.sh && devbox run -- terraform -chdir=terraform init -backend=false -input=false >/dev/null && devbox run -- terraform -chdir=terraform validate`
  Expected: `ok`, `Success! The configuration is valid.`

- [ ] **Step 5: Commit** — `feat(terraform): ADR-040 overlay repo inputs and list generator [skip ci]`

### Task 3: `examples/complete` wiring and docs

**Files:**
- Modify: `examples/complete/variables.tf` (append four variables), `examples/complete/main.tf` (module block, next to `argocd_github_repo_url` ~line 67)
- Modify: `examples/complete/README.md` (new `## Consumer overlay values (ADR-040)` after `## Ready defaults`)
- Modify: `docs/forking.md` (new `## Consumer overlay values (ADR-040)` before `## Known limits`)
- Modify: `docs/decisions/ADR-040-consumer-overlay-values.md` (Versions: server v3.2.6 confirmed live on k3d 2026-12-01)

- [ ] **Step 1: Implement** the four passthrough variables (Global Constraints
  defaults, descriptions "Off by default (ADR-040)"), and pass them to
  `module "k8s"`.
- [ ] **Step 2: Docs** — README: the four inputs, file convention, a tfvars
  example with a placeholder URL (`https://git.example.com/me/homelab-overlay.git`),
  order of operations (push file, then list app), and "own Secret" note.
  forking.md: upgrade coupling, names as contract, merge rules (link ADR-040
  Decision 7). No real consumer URL anywhere.
- [ ] **Step 3: Verify**

  Run: `devbox run -- terraform -chdir=examples/complete init -backend=false -input=false >/dev/null && devbox run -- terraform -chdir=examples/complete validate && devbox run -- terraform fmt -check -recursive terraform examples`
  Expected: valid, fmt clean.

- [ ] **Step 4: Commit** — `feat(examples): ADR-040 overlay passthrough variables, off by default [skip ci]`

### Task 4: Live verification on k3d (gated)

The k3d state lives in `/workspaces/homelab-sandbox-101/examples/complete`
(branch `test/t3-relay-k3d-evidence`, local overrides
`argocd_code_revision_override.tf`, `t3_relay_override.tf`), and **predates
ADR-039**: the six t3-relay objects sit at the root. A plan from this branch
without `terraform state mv` destroys namespace `t3-relay`, its Ingress and
certificate (`docs/runbooks/t3-relay-k3d.md`, "Existing state from before
ADR-039"; never run live).

**Files:**
- Create: `examples/complete/overlay/app-t3-relay.yaml` (fixture and consumer example: the ADR Decision 9 annotations, `icon: mdi-lan-connect`)
- Local only (gitignored, not committed): `*_override.tf` / `terraform.tfvars` in the sandbox workspace

- [ ] **Step 1: STOP — owner go-ahead.** Ask the owner to approve, in this
  order: (a) work in `/workspaces/homelab-sandbox-101` (switch it to this
  branch; untracked files stay); (b) back up state (`terraform state pull >
  <scratchpad>/pre-adr040.tfstate`) and run the six `state mv` from the
  runbook; (c) point `argocd_code_revision` at this branch. Do not continue
  without a written yes.
- [ ] **Step 2: Pre-flight plan, overlay off.** Push the branch. In the
  sandbox: record `kubectl get ingress -A | grep -i tailscale` and
  `kubectl -n tailscale-system get pods | grep '^ts-'`; run
  `devbox run -- terraform -chdir=examples/complete plan`.
  Expected: no create/replace/destroy of any `t3_relay` object, Ingress,
  namespace or `ts-*` proxy; `root` changes in place (three empty keys +
  revision). Anything else: stop, restore backup, report.
- [ ] **Step 3: Apply overlay off** and confirm every Application keeps its
  previous sync/health (`kubectl -n argocd get applications`), and the
  rendered `app-t3-relay` still has 2 sources.
- [ ] **Step 4: Apply overlay on** with local tfvars:
  `argocd_overlay_repo_url = "https://github.com/vymarkov/k8s-homelab.git"`,
  `argocd_overlay_revision = "<this branch>"`,
  `argocd_overlay_path = "examples/complete/overlay"`,
  `argocd_overlay_apps = ["app-t3-relay", "platform-reloader", "app-does-not-exist"]`.
  Expected plan: `root` in place only; no `repo-overlay` Secret (same URL as code repo).
- [ ] **Step 5: Smoke**
  - `app-t3-relay`: 3 sources, Synced; Ingress `t3-relay` has the
    `gethomepage.dev/*` annotations **and** the Tailscale annotation; same host
    and same `ts-*` proxy pod as Step 2.
  - Homepage lists "T3 Relay" (`kubectl -n homepage port-forward` + `curl`
    the page, grep the name).
  - `platform-reloader` (no file): ComparisonError mentioning
    `examples/complete/overlay/platform-reloader.yaml`; every other app
    unchanged.
  - `app-does-not-exist`: no Application created, no ApplicationSet error
    condition (`kubectl -n argocd get applicationset homelab -o yaml`).
- [ ] **Step 6: Own-credential check (best effort).** With
  `argocd_overlay_repo_url` set to the private `homelab-infra` and a test
  file there: record whether the k3d `argocd_github_token` reads it. Report
  the result either way; do not create a new token.
- [ ] **Step 7: Restore.** Remove `platform-reloader` and `app-does-not-exist`
  from the list, apply, confirm `platform-reloader` Synced/Healthy. Ask the
  owner whether to keep the overlay on and which revision the sandbox should
  track.
- [ ] **Step 8: Record evidence.** Update ADR-040 "Unverified" with results,
  commands and outcomes in the PR body (no secrets, no hostnames beyond the
  `-<env>` pattern). Commit `docs(adr-040): live k3d results [skip ci]`.

### Task 5: PR

- [ ] **Step 1:** Run local CI equivalents: `./scripts/check-homepage-appset.sh`,
  `./scripts/check-argocd-code-repo.sh`, `./scripts/check-homepage-tf.sh`,
  `./scripts/check-features-overlays.sh --against origin/master`,
  `scripts/check-fork-safe-workflows.sh`.
- [ ] **Step 2:** Final commit without `[skip ci]`
  (`git commit --allow-empty -m "ci: run checks"` if nothing left), push,
  open PR `feat: ADR-040 consumer overlay values` stacked on PR #141, link it,
  wait for checks.
