# Copilot instructions — k8s-homelab

Repository conventions, hard rules and task procedures live in
[AGENTS.md](../AGENTS.md). Read it before editing, even if your surface does
not load it automatically. It links the task skills under `.agents/skills/`
(adding an app, changing secrets, testing on k3d, writing an ADR, committing)
and the lazily loaded notes under `docs/agents/`.

Copilot-specific pointers:

- Commands run through mise: `mise exec -- <command>`, pinned by
  `mise.toml` (+ `mise.lock`). Docker engine start differs per environment:
  [docs/development-environment.md](../docs/development-environment.md).
- `.github/agents/justfile-compat-checker.agent.md` checks justfile functions
  against `justfile_min_version`.
- Pull requests: a PR that changes more than docs goes to review on a head
  commit whose CI ran and passed; a docs-only PR carries `[skip ci]`, head
  included (`committing-and-pushing` skill).
