# ADR-010: Coder envbuilder workspaces (Codespaces-like Dev Container UX)

## Status

Proposed (target for the published template; mark **Accepted** in the
implement PR that republishes envbuilder)

## Date

2026-09-28

## Context

[ADR-009](ADR-009-coder-github-external-auth.md) delivered GitHub App external
auth, auto-clone, and a **nested** Dev Container path: privileged
`docker:dind` sidecar + `devcontainers-cli` + `coder_devcontainer`. That
builds and starts this repo’s [`.devcontainer/`](../../.devcontainer/)
successfully, but **Open / Terminal on the workspace attaches to the outer
agent** (`main`). The real environment is a **sub-agent**; operators must
open that row separately. That is not Codespaces UX.

GitHub Codespaces: the machine **is** the Dev Container — IDE attach is
single-layer. Lab goal (ADR-007 Phase F / ADR-009 done-when) was “private
repo workspace ≈ Codespaces.” Nested CLI meets auto-start; it does **not**
meet auto-attach.

**License / edition:** lab runs Coder **CE**.

### Why envbuilder is in maintenance mode (upstream)

[`coder/envbuilder`](https://github.com/coder/envbuilder) is in **maintenance
mode** (no new features planned). That is a **product strategy** choice, not
a statement that envbuilder is broken:

- Coder’s 2025 Dev Container rework
  ([coder/coder#16491](https://github.com/coder/coder/issues/16491)) moved the
  **supported** path to the industry-standard **Dev Containers CLI** inside
  the workspace (nested container + dashboard sub-agent). Goals: fuller Dev
  Container spec support (IDE customizations, compose, mounts), clearer
  rebuild/in-sync feedback, better repo UX, easier admin setup.
- Envbuilder implements only a **subset** of the spec and “unwraps”
  `devcontainer.json` into the **workspace image itself** (no
  container-in-container). Coder now treats that as **legacy / fallback** —
  useful when a Docker socket inside the workspace is unavailable — not as
  the default recommendation. See registry
  [kubernetes-envbuilder](https://registry.coder.com/templates/coder/kubernetes-envbuilder)
  banner and [coder/coder#18100](https://github.com/coder/coder/issues/18100).

Upstream optimized for **spec compatibility and nested management**. This lab
optimizes for **Codespaces-like single-layer attach**. Those goals conflict;
we deliberately pick the attach UX.

### Lab choice

**We will use envbuilder** as the primary Dev Container runtime so a private
repo workspace approximates GitHub Codespaces: one agent, Open/SSH lands
inside the built `.devcontainer` environment (tools, user, repo under
`/workspaces`). We accept maintenance mode and partial-spec risk for that UX.
Nested DinD remains the interim published template until this ADR is
**Accepted**.

**Unchanged:** Pocket ID UI login; GitHub App external auth (`primary-github`);
CE one provider; `coder-workspaces` / `local-path` from
[ADR-008](ADR-008-coder-templates-k8s.md).

### Codespaces vs Coder (attach)

| Aspect | GitHub Codespaces | Coder nested (ADR-009 §5, interim) | Coder envbuilder (this ADR) |
| --- | --- | --- | --- |
| Open / IDE | Inside `.devcontainer` | Outer agent `main` | VS Code Desktop, Cursor, SSH, WebStorm (not code-server gate) |
| Layers | One | Outer + DinD sidecar + nested container | One (pod = built image) |
| Sub-agent | N/A | Required for real tools | Not required for primary work |
| Docker in env | Feature / VM | Nested DinD via sidecar | In-image `docker-in-docker` (privileged) |

## Decision

1. **Primary Dev Container runtime:** rewrite template
   [`coder/templates/kubernetes/`](../../coder/templates/kubernetes/) to the
   **envbuilder** pattern (`ghcr.io/coder/envbuilder` builds from
   `devcontainer.json` / Dockerfile; Coder agent runs **in** that
   environment). Use the registry
   [kubernetes-envbuilder](https://registry.coder.com/templates/coder/kubernetes-envbuilder)
   shape as the baseline (`ENVBUILDER_GIT_URL`, init script → agent). Pin an
   envbuilder image **release tag** (avoid relying on `:latest` long-term).
2. **Codespaces-like UX:** Attach paths that must work for Acceptance:
   **VS Code Desktop** (Coder / Remote-SSH — **not** browser code-server),
   **Cursor**, **SSH**, and **JetBrains WebStorm** (Gateway / WebStorm app).
   Each lands in the built environment (container user / tools from the image
   and `.devcontainer`, repo under `/workspaces`) — **no** nested
   `coder_devcontainer` sub-agent. Browser **code-server** is optional and
   **not** an Acceptance gate. This repo’s `devcontainer.json` may omit
   `remoteUser` (identity can come from the Dockerfile `USER`); done-when
   checks the effective user/tools, not a required JSON field.
3. **Keep ADR-009 auth + default repo (A+B intent):** GitHub App external
   auth, Link-before-create, default `git_repo` =
   `https://github.com/vymarkov/k8s-homelab.git`. **Any private GitHub HTTPS
   URL the App can access is allowed**; default is this lab repo — not a
   single-repo-only template. **Clone wiring supersedes
   ADR-009 Decision §4:** use envbuilder Git URL / credentials from external
   auth — **not** the outer-agent [`git-clone`](https://registry.coder.com/modules/coder/git-clone)
   module to `~/k8s-homelab`. **Empty `git_repo` is forbidden** (required
   parameter / create fails) — Codespaces-like: always a repo URL. Operators
   may point at another URL, not clear it. Add a create-time **`git_ref`
   (branch/tag/commit) parameter** wired into envbuilder (e.g.
   `ENVBUILDER_GIT_URL` + ref / clone depth options per registry template) so
   create picks repo **and** ref — closer to Codespaces branch choice.
   **Default `git_ref` is empty** = clone/build the repository **default
   branch** (git/`HEAD` resolution — do **not** hardcode `main`/`master` as
   the template default). Operators may set an explicit branch, tag, or
   commit. **`git_repo` and `git_ref` are
   immutable after create** (same posture as ADR-008 disk): changing repo or
   ref means a **new workspace** (or recreate), not an in-place parameter
   edit. Acceptance inventory (done-when E) is validated against **this**
   repo’s `.devcontainer`; other repos are best-effort if their
   `devcontainer.json` fits envbuilder.
4. **Persistent disk = `/workspaces`:** ADR-008’s create-time disk parameter
   (64–128 Gi, `local-path`) mounts as the envbuilder **workspaces** PVC at
   `/workspaces` (repo + durable workspace data). Do **not** keep a separate
   outer-agent home PVC at `/home/coder` for the primary path. Size/ceiling
   semantics from ADR-008 stay; mount path follows envbuilder.
5. **Drop as primary:** privileged `docker:dind` **sidecar**,
   `devcontainers-cli` module, `coder_devcontainer` resource, outer-agent
   Docker wait + nested sub-agent workflow, and **browser code-server**
   (`coder_app` / install script) — not shipped on the envbuilder primary
   path (Desktop IDEs + SSH + WebStorm only).
6. **Privileged pods remain:** this repo’s
   [`.devcontainer/devcontainer.json`](../../.devcontainer/devcontainer.json)
   includes `docker-in-docker`. That feature runs **inside** the
   envbuilder-built workspace. Upstream often pitches envbuilder for
   *non*-privileged / no-Docker-socket clusters; **this lab still needs
   privileged** (or a documented equivalent) so in-image Docker matches Codespaces
   DinD. Amend [ADR-008](ADR-008-coder-templates-k8s.md) Decision §7
   accordingly. Do **not** apply a restricted PSA to `coder-workspaces`
   without an exemption.
7. **Image cache:** optional `ENVBUILDER_CACHE_REPO` / `envbuilder_cached_image`
   is a **later** speed-up — **not** an Acceptance gate. v1 may ship with
   cold full builds; document cold-start cost in operator docs. Cache does
   not block Accepted if Decision § inventory (done-when E) is green.
8. **Horizon:** envbuilder stays primary while it can build **this** repo’s
   `.devcontainer` and deliver single-layer attach. Revisit **prebuilt image
   (CI → registry)** if cold starts or spec gaps block the lab; do **not**
   return to nested DinD as primary solely because upstream prefers the CLI.
   Nested remains interim only until this ADR is Accepted.
9. **Supersession:** when this ADR is **Accepted**, it supersedes ADR-009
   Decision §4 (clone via `git-clone` / `~/…`) **and** §5 (DinD +
   `coder_devcontainer` as primary), and flips ADR-009’s “Envbuilder as
   primary → Defer” to **Accepted**. Until then, treat Decision above as the
   **target**. ADR-009 remains authoritative for external auth and Link
   GitHub.

## Alternatives Considered

### Keep nested DinD + always open the sub-agent

- Pros: Already shipped; matches current Coder product direction (post–Dev
  Container rework).
- Cons: Does not meet Codespaces attach UX; two agents forever.
- **Rejected** as primary.

### Prebuilt image from `.devcontainer` (CI → registry)

- Pros: Faster starts; single-layer attach; no envbuilder runtime.
- Cons: Image pipeline, tags, rebuild-on-devcontainer-change ops.
- **Rejected** for v1; **official fallback** if envbuilder cold start or
  partial-spec gaps block the lab (see Decision §8).

### Envbuilder deferred (ADR-009)

- Pros: Prefer upstream “supported” nested CLI.
- Cons: Nested CLI cannot deliver single-layer attach; rework prioritized
  spec fidelity over Codespaces-like attach.
- **Superseded** — envbuilder is primary for this lab’s UX goal despite
  maintenance mode.

### Sysbox / non-privileged DinD

- Pros: Smaller host blast radius.
- Cons: Not on this lab’s k3s nodes.
- **Deferred** (same as ADR-008).

## Consequences

**Positive:** Open workspace ≈ Codespaces; one agent; `.devcontainer` remains
the source of truth; ADR-009 GitHub Link flow unchanged.

**Risks / gaps for implementers:**

- Envbuilder is maintenance-mode and implements a **subset** of the Dev
  Container spec. **Acceptance is blocked** until this repo’s
  `devcontainer.json` works end-to-end under envbuilder — **features**
  (including custom ones: direnv, DinD, sshd, tmux, truenas-cli, pmx-cli,
  cursor-agent, eget, …), **mounts** (including named volume
  `k8s-homelab-local` → `/home/node/.local`), **lifecycle hooks**
  (`postCreateCommand` / `postAttachCommand`), and the effective container
  user. Do **not** Accept with “deferred” gaps; fix template/mapping or the
  `.devcontainer` until the inventory is green. If a gap is truly
  unsupportable upstream, that is a Decision change (prebuilt fallback or
  ADR amend) — not a silent skip in the implement PR.
- Feature/base image pulls during build assume **public GHCR** (and similar)
  for v1 — **no** registry pull secret in the template for Acceptance. If
  rate limits or private feature images block the inventory, that is a
  follow-up (or ADR amend), not a silent v1 requirement.
- Existing nested DinD workspaces stay on the old template until operators
  **recreate or update** after republish. **No forced fleet migration** —
  operator docs must explain recreate; mixed interim+envbuilder fleet is
  allowed until operators move.
- Privileged workspace pods still enlarge blast radius (in-image Docker) —
  intentional for Codespaces-like DinD, not because envbuilder requires it.
- In-workspace `git checkout` to another branch does **not** rebuild the
  envbuilder image. If `.devcontainer` differs on that branch, operators
  must **manual rebuild or recreate** (new workspace with the desired
  `git_ref`). Document this Codespaces-gap in operator docs — not an
  Acceptance gate for dashboard rebuild UX.

### Authentication (unchanged)

| Concern | Mechanism |
| --- | --- |
| Coder UI | Pocket ID OIDC — ADR-007 |
| Private GitHub clone / envbuilder Git | External auth `primary-github` — ADR-009 |

## Implementation notes

**This ADR** is documentation-first (**Proposed** until the template ships).
Mark **Accepted** in the implement PR that republishes the template.

**Doc cross-links (ADR-008/009 status, [coder-platform.md](../coder-platform.md)
target wording):** done with this ADR. Re-verify operator steps after the
template lands.

**Done when** (implement PR):

| Step | Work | Done when |
| --- | --- | --- |
| A | Rewrite `coder/templates/kubernetes/` to envbuilder; pin envbuilder tag; required `git_repo` + `git_ref`; single `/workspaces` PVC (ADR-008 size); republish via `coderd_template` | New workspace builds from `.devcontainer` at chosen ref |
| B | Remove DinD sidecar / `coder_devcontainer` / outer `git-clone` / outer Docker wait / **code-server** | Single agent in dashboard; Desktop IDEs + SSH + WebStorm only |
| C | UX check | **VS Code Desktop**, **Cursor**, **SSH**, and **JetBrains WebStorm** each land in the built env with tools + effective user — no sub-agent; code-server not required |
| D | Operator docs: cold-start + node headroom for build scratch; optional recreate of old nested workspaces; required immutable `git_repo`/`git_ref`; in-workspace branch switch ≠ image rebuild; verify [docs/coder-platform.md](../coder-platform.md) | Operators follow envbuilder path end-to-end |
| E | Feature inventory (strict) | Every feature, mount, and lifecycle hook in this repo’s `.devcontainer` works under envbuilder — no deferred gaps for Acceptance |

Amends [ADR-008](ADR-008-coder-templates-k8s.md) (privileged shape + disk mount
path) and [ADR-009](ADR-009-coder-github-external-auth.md) (clone §4 + Dev
Container §5).
