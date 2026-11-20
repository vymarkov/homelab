---
name: justfile
description: Use when editing justfiles, Just recipes that write .env, or CI that feeds Garage/AWS/S3 env aliases into just — duplicated string literals, the same value under two names (GARAGE_DEFAULT_* and AWS_*), new export/assignment lines, deprecated Just functions (`env_var_or_default`, `set windows-shell`), or adding a recipe whose platform support is unknown.
---

# Justfile

## Overview

Each semantic value is declared **once** in the justfile (or once in the shell that writes `.env`). Every consumer references that name. Duplicating the same literal under two env keys is a bug waiting to drift.

**Violating the letter of this rule is violating the spirit of the rule.**

## When to Use

- Adding or changing Just variables / `export` lines
- Recipes that `printf` / `cat` a `.env` for Compose + provision
- CI steps that write the file Just's `dotenv-load` reads
- Review: same string appears twice in a justfile or adjacent workflow step
- Review: the justfile still calls a deprecated Just function or setting
- Adding a recipe or changing its shebang / shell / commands (ask about target platforms first)

**Not this skill:** Just recipe syntax itself (use community `casey/just`); project-only path layout (put that in AGENTS.md).

## Core Pattern

```just
# ❌ BAD — same secret typed twice; one rename drifts
write-garage-env outfile:
    #!/usr/bin/env bash
    printf '%s\n' \
      'GARAGE_DEFAULT_ACCESS_KEY=GKdrtestci000000000001' \
      'AWS_ACCESS_KEY_ID=GKdrtestci000000000001' \
      >"{{outfile}}"

# ✅ GOOD — declare once, reference twice
access_key := "GKdrtestci000000000001"
secret_key := "drtestci-garage-secret-key-not-for-prod-0001"
bucket := "cnpg"

write-garage-env outfile:
    #!/usr/bin/env bash
    umask 077
    printf '%s\n' \
      'GARAGE_DEFAULT_ACCESS_KEY={{access_key}}' \
      'AWS_ACCESS_KEY_ID={{access_key}}' \
      'GARAGE_DEFAULT_SECRET_KEY={{secret_key}}' \
      'AWS_SECRET_ACCESS_KEY={{secret_key}}' \
      'GARAGE_DEFAULT_BUCKET={{bucket}}' \
      'S3_BUCKET={{bucket}}' \
      >"{{outfile}}"
```

Shell-only writers (no Just interpolation) still declare once:

```bash
ak=GKdrtestci000000000001
printf '%s\n' "GARAGE_DEFAULT_ACCESS_KEY=$ak" "AWS_ACCESS_KEY_ID=$ak"
```

Prefer a just recipe that owns the values; CI calls `just write-garage-env …` instead of re-stating literals in YAML.

## Quick Reference

| Need | Do |
|------|----|
| One value, many env names | One `name := "…"` (or shell `ak=…`), expand into each key |
| Paths / cluster names | Top-level `repo :=`, `source_cluster :=` — reuse `{{repo}}` |
| Optional overrides | `env("VAR", default)` once; don't hardcode default again |
| CI + just dotenv | Recipe or shell vars once → write `.env`; no copy-paste of the secret string in the workflow |

## Deprecated Just Functions (check every justfile you touch)

`just` parses deprecated aliases **without warning** on current releases, so a
green recipe or `just --evaluate` is not proof the justfile is current. Grep
before editing, and fix what it finds in the same change:

```bash
grep -rnE --include=justfile \
  '\benv_var_or_default\(|\benv_var\(|set[[:space:]]+windows-(shell|powershell)\b' \
  . | grep -v -e node_modules -e '.worktrees'
```

| Deprecated | Use instead | Notes |
|------------|-------------|-------|
| `env_var(key)` | `env(key)` | deprecated alias |
| `env_var_or_default(key, default)` | `env(key, default)` | deprecated alias |
| `set windows-shell := [...]` | `set shell := [...]` + `[windows]` attribute | deprecated setting |
| `set windows-powershell` | `set shell := [...]` + `[windows]` attribute | deprecated setting |
| `foo = "…"` assignment / alias / export | `foo := "…"` | hard error on modern `just` |

`which()` is not deprecated, but it is unstable and needs `set lists` since
just 1.53; use `require("tool")` when the tool must exist. Pin the repo's
`justfile_min_version` to the oldest release you actually support, not the
devbox-pinned version.

## Platform Support (ask before writing a recipe)

When adding a new recipe, or changing an existing recipe's shebang, shell, or
commands, **ask the user which platforms it must run on before writing it**.
Do not infer "Linux only" from Linux CI, k3d, devbox, or the rest of the repo.
Silence is not an answer.

Ask one question with these options:

- **Linux only** — this homelab's default; bash + GNU coreutils is fine
- **POSIX / unix (Linux + macOS)** — no GNU-only flags, no `mapfile`, no `/bin/sh`-incompatible syntax
- **Windows too** — needs `set shell` with a `[windows]` variant, `[windows]`-only recipes where split, and `quote()` for paths

Then make the recipe honest about the answer:

- **Linux only:** a `#!/usr/bin/env bash` shebang recipe is fine; say `# Linux only` in the recipe doc comment when commands are GNU-specific.
- **POSIX / unix:** prefer a plain `sh -eu` recipe or split platform-specific recipes with `[unix]` / `[windows]`; macOS ships bash 3.2, not 5.
- **Windows:** never leave a bash shebang as the only implementation; avoid `/bin/sh`, `chmod`, `$SECONDS`, `printf %q`, and GNU-only flags.

Portability traps to re-check before claiming a platform works:

| Construct | Linux | macOS | Windows |
|-----------|-------|-------|---------|
| `#!/usr/bin/env bash` | fine | bash 3.2 | absent |
| `mapfile`, `${var,,}`, `%q` | bash 4+ | bash 3.2 fails | n/a |
| `sed -i`, `date -d`, `readlink -f`, `grep -P` | GNU | BSD differs | n/a |
| Paths / quoting | `quote()` | `quote()` | `quote()` always |

## Iron Law

```
NO SECOND COPY OF THE SAME SEMANTIC LITERAL
```

Second copy? Delete it. Wire a reference. No exceptions for "CI only", "test keys", or "aliases must be explicit".

## Common Rationalizations

| Excuse | Reality |
|--------|---------|
| "Keep aliases explicit / no abstractions" | Two names, one value = one declaration + two references. Explicit ≠ duplicated. |
| "Same shape as the reviewed printf block" | Reviewed duplication is still duplication; fix the shape once. |
| "Faster to ship duplicate literals" | Drift costs more than one `:=` line. |
| "Just this once for fixed CI keys" | Fixed keys still change once; one edit must update every alias. |
| "Don't refactor the justfile" | Owning the value in Just (or one shell var) is the minimal correct change. |

## Red Flags — STOP and Declare Once

- Same quoted string on two consecutive `printf` / env lines
- `GARAGE_DEFAULT_ACCESS_KEY=…` and `AWS_ACCESS_KEY_ID=…` with identical right-hand sides typed out
- Workflow YAML repeats values that a just recipe or `gen-env.sh`-style `$ak` already owns
- `env_var(`, `env_var_or_default(`, or `set windows-shell` in a justfile
- Writing a bash/GNU-specific recipe without asking whether Linux-only is acceptable
- "Authority said no abstractions" used to justify copy-paste

**All of these mean:** introduce one assignment, replace the second literal with a reference.

## Common Mistakes

- Putting the only declaration in YAML and hoping Just stays in sync — Just (or the writer recipe) should own defaults; CI passes overrides via env when needed
- Using Just `export FOO := env(...)` (or the deprecated `env_var_or_default(...)`) and also hardcoding the same default inside a recipe body
- Treating `just` exit 0 as a deprecation check — deprecated aliases parse silently; only the grep above catches them
