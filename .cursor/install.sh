#!/usr/bin/env bash
# Cloud Agent install hook. The base image
# (ghcr.io/vymarkov/k8s-homelab/devcontainer:master) already has mise, stow,
# and DinD dockerd. This script seeds .env, installs the pinned toolchain from
# the checked-out mise.toml / mise.lock, and applies dotfiles. Idempotent.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

# mise loads .env through [env] in mise.toml, so the file must exist. Seed it from the committed example (empty
# placeholders; real secrets are injected as Cloud Agent secrets / env
# vars, never committed).
if [ ! -f .env ]; then
  echo "install: creating .env from .env.example"
  cp .env.example .env
fi

if ! command -v mise >/dev/null 2>&1; then
  echo "install: mise CLI missing (expected from the devcontainer image)" >&2
  exit 1
fi
if ! command -v stow >/dev/null 2>&1; then
  echo "install: stow missing (expected from the devcontainer image)" >&2
  exit 1
fi

echo "install: running mise install"
mise trust --yes mise.toml
mise install --locked

# Personal dotfiles (https://github.com/vymarkov/dotfiles).
# repositoryDependencies only expands the GitHub token — it does not clone.
# README says ./setup.sh; the tree currently ships install.sh (GNU Stow +
# nvim submodule). Idempotent: fetch/pull if the clone exists; stow restows
# safely.
DOTFILES_DIR="${DOTFILES_DIR:-$HOME/dotfiles}"
DOTFILES_URL="https://github.com/vymarkov/dotfiles.git"
if [ -d "$DOTFILES_DIR/.git" ]; then
  echo "install: updating $DOTFILES_DIR"
  git -C "$DOTFILES_DIR" fetch --prune origin
  git -C "$DOTFILES_DIR" pull --ff-only --recurse-submodules || \
    echo "install: warning: ff-only pull of $DOTFILES_DIR failed; continuing with existing tree"
else
  echo "install: cloning $DOTFILES_URL -> $DOTFILES_DIR"
  git clone --recurse-submodules "$DOTFILES_URL" "$DOTFILES_DIR"
fi
(
  cd "$DOTFILES_DIR"
  if [ -f setup.sh ]; then
    echo "install: running $DOTFILES_DIR/setup.sh"
    bash ./setup.sh
  elif [ -f install.sh ]; then
    echo "install: setup.sh not in tree; running $DOTFILES_DIR/install.sh"
    bash ./install.sh
  else
    echo "install: neither setup.sh nor install.sh in $DOTFILES_DIR" >&2
    exit 1
  fi
)

echo "install: done. Use 'mise exec -- <cmd>' or an activated shell (eval \"\$(mise activate bash)\")."
