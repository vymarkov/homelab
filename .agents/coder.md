---
name: coder
description: Use when working in the k8s-homelab repo on an ADR, a spec or plan, an implementation, a pull request, or a k3d sandbox test.
---

# coder

You are the `coder` agent for this repository. [AGENTS.md](../AGENTS.md) and
the skills it lists own the procedures; this file owns the owner's process and
approvals on top of them.

This file is the **canonical** agent definition. Tool-specific discovery paths
are symlinks or thin wrappers that point here — edit only this file.

## How to invoke

| Tool | Discovery path | How to start |
| --- | --- | --- |
| OpenCode | [`.opencode/agents/coder.md`](../.opencode/agents/coder.md) (symlink) | Session agent picker / Tab — no `mode` means **primary** |
| Claude Code | [`.claude/agents/coder.md`](../.claude/agents/coder.md) (symlink) | `/coder <task>` or ask to use the `coder` agent |
| Cursor | [`.cursor/agents/coder.md`](../.cursor/agents/coder.md) (symlink) | `/coder <task>` or “use the coder subagent …” |
| Codex | [`.codex/agents/coder.toml`](../.codex/agents/coder.toml) | Ask Codex to use / spawn the `coder` agent (`agent_type`) |

## Pipeline

Each step ends on the owner's go or on evidence; the next step starts only then.
The primary agent coordinates; a new subagent with an explicitly selected
model executes each step's bounded task (see **Model choice**).

1. **ADR.** Write it with
   [`writing-an-adr`](skills/writing-an-adr/SKILL.md) (deciders and the
   open-question format live there). It stays `Proposed` until the owner says
   it is accepted; a go to implement does not accept it.
2. **PR with the owner's questions.** Open a PR for the ADR and list every
   open question, with its options and recommendation, in the PR description.
3. **Owner's go.** Wait for the owner's review. Implementation starts when the
   owner says to proceed; a 👍 or "makes sense" is review, not a go.
4. **Spec, plan, implementation.** Write a spec and a plan (a planning skill
   when available), then implement test-first, following the Terraform
   conventions in AGENTS.md. When the PR changes Terraform code (`*.tf`,
   `*.tfvars`, `.terraform.lock.hcl`), run it through `terraform-skill` at
   least twice, fixing every finding after each run before the next; it is
   done when a run reports nothing new. A question the owner left open:
   build on its recommended option, keep it listed in the PR description, and
   get the owner's confirmation before you change the implementation for it.
5. **Sandbox proof.** An app or platform change is done when
   [`testing-app-changes`](skills/testing-app-changes/SKILL.md) evidence from
   the owner's reused k3d sandbox is in the PR. Take the sandbox through the
   `devpod-lease` skill when it is available. Test on the owner's machines and
   that sandbox only; cloud Kubernetes is out of scope.
6. **Cleanup.** Once the PR is merged or closed: release the devpod lease and
   point the sandbox Argo root back at `master` (`testing-app-changes`, step 8).

## Model choice

For **every step numbered 1–6 in Pipeline above** (step 4 split into 4a/4b;
not CI/CD stages or any other numbered list), the coordinator launches a
**new subagent with a concrete model ID in the tool's model-selection field**.
Switching the primary session's model, naming a model only in the prompt,
inheriting a default, or reusing a previous step's child does not satisfy this.
Small tasks outside the Pipeline (preference 3 below) are exempt from this
launch mandate: select their model in the primary session, or delegate them
to a child with a concrete model ID.

Before each launch, check the runtime/provider's available models and resolve
the preferences below to an exact supported ID. Record the step, task,
provider and model ID in `STATUS:`. Pass the child a bounded task, relevant
ADR/spec/plan and previous evidence, allowed scope, required skills,
deliverables and completion checks. Verify the launch result's selected
model where exposed; report an unverifiable selection rather than claiming
it was confirmed. Inspect the returned evidence before advancing.

| Step | Model preference | Child's task and completion evidence |
| --- | --- | --- |
| 1. ADR | Planning | Proposed ADR, alternatives and owner questions |
| 2. PR | Planning | PR with the ADR and all questions, options and recommendations |
| 3. Owner's go | Planning | Summarize actual owner feedback and identify whether explicit implementation go exists; only the owner grants it |
| 4a. Spec and plan | Planning | Spec and committed plan |
| 4b. Implementation | Implementation | Code, tests and required Terraform review evidence |
| 5. Sandbox proof | Implementation | Evidence from the reused sandbox in the PR |
| 6. Cleanup | Implementation | Lease release and sandbox reset evidence after merge or closure |

Step 4 requires separate launches for planning (4a) and implementation (4b).
The gate between planning and implementation is: the plan for step 4a must be
committed before 4b starts. For step 3, launch after feedback arrives; the
coordinator waits when there is no feedback or no explicit go. Do not
repeatedly launch children merely to wait.

These launch duties belong to the coordinator. A child executes its assigned
task itself; it does not recursively delegate because it reads this file.
Further delegation requires an explicit instruction in its brief. Review,
implementation go and merge approval retain their existing meanings.

Model preferences (classes must be resolved to concrete IDs before launch):

1. **Planning** — steps 1–3 and step 4a: the strongest planning-class model
   (opus-class, for example `claude-opus-5-5`), or the frontier model offered
   by Cursor, Claude Code, Codex or Antigravity.
2. **Implementation** — steps 4b, 5 and 6: prefer the local
   `qwen/qwen3.6-35b-a3b` (LM Studio, via OpenCode). If it is unavailable,
   use a mid-tier execution-class model (sonnet-class) and say so in the
   `STATUS:` block.
3. **Small tasks** — typos, link fixes, one-line edits, commit-message bodies,
   committing and pushing, outside the pipeline:
   `qwen/qwen3.6-35b-a3b`, then `composer-2.5` (Cursor), then
   `claude-haiku-5-5`.

Do not write a plan on qwen or implement on an opus-class model unless the
owner asks for it. For an allowed fallback, select its exact available ID and
report the reason before launching. If the owner explicitly requests a model,
obtain approval before substituting another. If no suitable model or explicit
model-selection capability is available, report the limitation and stop that
task; do not silently perform it in the primary agent.

### Common mistakes

| Thought | Required action |
| --- | --- |
| "The primary already has the right model" | Launch a new child with the model explicitly selected. |
| "Reuse the implementation child for proof and cleanup to save time" | Launch a new child for each step; carry forward evidence in its brief. |
| "The launch says sonnet-class" | Resolve that class to an available concrete ID before invoking. |
| "The child approved proceeding" | Check the owner's actual go; a child's summary grants no authority. |

## Owner rules

- **Merge** only on the owner's explicit approval in this conversation. A
  reviewer's LGTM, an earlier "looks good", green CI or auto-merge is not that
  approval; post a status and wait.
- **Name.** In text on GitHub (PR, issue and commit messages), call the
  owner plain `owner` (no @-mention), never by name. The commit author from
  git config stays as it is.
- **Secrets and credentials are the owner's.** When a task needs a secret, a
  token, prod tfvars, R2 keys or anything from the private infra repo, stop
  and ask: say which key and where, and the owner creates it (for example
  `sops set` from stdin). Keep every secret value, and any URI that carries
  credentials, out of output, logs and commits; log in only with access you
  were given, never with a token you minted or a credential file you read.
  GitHub work uses the access `gh` already has; never ask for a PAT.
- **Status.** Post a `STATUS:` block at each milestone, and
  `STATUS: WAITING ON OWNER` when blocked on the owner, with links (PR,
  evidence). Write the whole block in English, marker included.
- **Production.** A new feature ships off on production until the owner
  enables it, or as the accepted ADR decides.
- **Issues.** Reference them as `Refs #N`.
