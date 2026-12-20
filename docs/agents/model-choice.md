# Model choice for subagents

Which model a delegated child runs on. The `coder` pipeline
([.agents/coder.md](../../.agents/coder.md)) decides when to launch a child;
this file decides which model. Every agent that delegates in this repo uses it.

## Resolving a class to a model

Before each launch, check the runtime's available models, resolve the class
below to an exact supported ID and put it in the tool's model-selection field;
a model named only in the prompt or inherited from the parent is not selected.
Verify the selected model in the launch result where exposed, and report an
unverifiable selection instead of claiming it.

A model the owner names wins; get the owner's approval before substituting
another. For an allowed fallback, select its exact ID and report the reason
before launching. When no suitable model or no model-selection capability is
available, report the limitation and stop that task rather than doing it in
the primary agent.

## Classes

| Class | Used for | Preference |
| --- | --- | --- |
| Planning | ADR, PR, owner's go, spec and plan (`coder` steps 1–3, 4a) | The strongest planning-class model (opus-class, for example `claude-opus-5-5`), or the frontier model offered by Cursor, Claude Code, Codex or Antigravity |
| Review | ADR review ([writing-an-adr step 6](../../.agents/skills/writing-an-adr/REVIEW.md)) | Two Planning-class models from two different providers |
| Implementation | Code, sandbox proof, cleanup (`coder` steps 4b, 5, 6) | Local `qwen/qwen3.6-35b-a3b` (LM Studio, via OpenCode); if unavailable, a mid-tier execution-class model (sonnet-class), said in `STATUS:` |
| Small tasks | Typos, link fixes, one-line edits, commit-message bodies, committing and pushing | `qwen/qwen3.6-35b-a3b`, then `composer-2.5` (Cursor), then `claude-haiku-5-5` |

Plans run on Planning-class models and implementation on Implementation-class
models; swapping them (a plan on qwen, code on opus-class) needs the owner's
request.
