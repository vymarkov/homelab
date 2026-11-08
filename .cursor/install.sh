#!/usr/bin/env bash
# Cloud Agent install hook. The base image
# (ghcr.io/vymarkov/k8s-homelab/devcontainer:master) already has single-user
# Nix, devbox, stow, and DinD dockerd. This script seeds .env, exposes that
# Nix profile to shells, refreshes the pinned toolchain from the checked-out
# devbox.json, and applies dotfiles. Idempotent.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

NIX_PROFILE_SH="$HOME/.nix-profile/etc/profile.d/nix.sh"

# .envrc loads .env via direnv (`devbox generate direnv --env-file .env`),
# so the file must exist. Seed it from the committed example (empty
# placeholders; real secrets are injected as Cloud Agent secrets / env
# vars, never committed).
if [ ! -f .env ]; then
  echo "install: creating .env from .env.example"
  cp .env.example .env
fi

if [ ! -e "$NIX_PROFILE_SH" ]; then
  echo "install: Nix profile missing at $NIX_PROFILE_SH (expected from the devcontainer image)" >&2
  exit 1
fi
if ! command -v devbox >/dev/null 2>&1; then
  echo "install: devbox CLI missing (expected from the devcontainer image)" >&2
  exit 1
fi
if ! command -v stow >/dev/null 2>&1; then
  echo "install: stow missing (expected from the devcontainer image)" >&2
  exit 1
fi

# The image puts Nix on PATH. Also source it from bashrc so non-login shells
# see the profile. The upstream installer only edits ~/.profile.
if [ ! -e /etc/profile.d/nix-single-user.sh ]; then
  echo "install: adding system-wide Nix profile snippet"
  sudo tee /etc/profile.d/nix-single-user.sh >/dev/null <<EOF
# Single-user Nix (k8s-homelab devcontainer image)
if [ -e "$NIX_PROFILE_SH" ]; then
  . "$NIX_PROFILE_SH"
fi
EOF
fi
if ! grep -q "nix-single-user.sh" /etc/bash.bashrc 2>/dev/null; then
  echo '[ -e /etc/profile.d/nix-single-user.sh ] && . /etc/profile.d/nix-single-user.sh' \
    | sudo tee -a /etc/bash.bashrc >/dev/null
fi

# shellcheck disable=SC1090
. "$NIX_PROFILE_SH"

echo "install: running devbox install"
export DEVBOX_NO_PROMPT=1
devbox install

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

echo "install: done. Use 'devbox run -- <cmd>' or 'devbox shell' to use the toolchain."
