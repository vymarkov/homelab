#!/usr/bin/env bash
# Cloud Agent install hook: provision the devbox/Nix toolchain and materialize
# all pinned tools declared in devbox.json (terraform, kubectl, helm, sops, age,
# argocd, yq, ...). This runs after the repository is checked out and must be
# idempotent — it is safe to run repeatedly and against cached/partial state.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

# 1. devbox.json uses `env_from: .env`, so the file must exist. Seed it from the
#    committed example (values are empty placeholders; real secrets are injected
#    as Cloud Agent secrets / env vars, never committed).
if [ ! -f .env ]; then
  echo "install: creating .env from .env.example"
  cp .env.example .env
fi

# 2. Install Nix (Determinate installer) in daemon mode without systemd, which is
#    how Cloud Agent VMs run. Guarded so re-runs are no-ops.
if [ ! -e /nix/var/nix/profiles/default/bin/nix ]; then
  echo "install: installing Nix (Determinate, --init none)"
  curl --proto '=https' --tlsv1.2 -sSf -L https://install.determinate.systems/nix -o /tmp/nix-install.sh
  sudo sh /tmp/nix-install.sh install linux --init none --no-confirm
fi

# 3. Start the Nix daemon (background mode) so the (non-root) build user can
#    build derivations during this install. start.sh --background is idempotent
#    and returns once the daemon is ready. Per-boot startup is handled by the
#    `start` hook (start.sh in foreground mode).
bash "$REPO_ROOT/.cursor/start.sh" --background

# 4. Make nix available in this shell.
# shellcheck disable=SC1091
. /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh

# 5. Install the devbox CLI if missing.
if ! command -v devbox >/dev/null 2>&1; then
  echo "install: installing devbox CLI"
  curl -fsSL https://get.jetify.com/devbox | FORCE=1 bash
fi

# 6. Materialize the pinned toolchain. Idempotent by design.
echo "install: running devbox install"
export DEVBOX_NO_PROMPT=1
devbox install

echo "install: done. Use 'devbox run -- <cmd>' or 'devbox shell' to use the toolchain."
