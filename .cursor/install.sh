#!/usr/bin/env bash
# Cloud Agent install hook: provision the devbox/Nix toolchain and materialize
# all pinned tools declared in devbox.json (terraform, kubectl, helm, sops, age,
# argocd, yq, docker-client, ...). Runs after the repository is checked out and
# must be idempotent — safe to run repeatedly and against cached/partial state.
#
# Design note: we use SINGLE-USER Nix (store owned by the invoking user, no
# nix-daemon). Cloud Agent VMs have no systemd and do not reliably run a
# per-boot hook, so a daemon-based install would need a process restarted on
# every boot. Single-user Nix needs no daemon: the /nix store is captured in the
# environment snapshot and works immediately on boot, so no `start` hook is
# required.
#
# Docker Engine: install docker.io (CLI + dockerd) via apt. Cloud Agent VMs
# have no systemd, so we do **not** start dockerd here (install must terminate
# and its process tree does not survive a later boot). `.cursor/start-docker.sh`
# (the environment.json `start` hook) launches dockerd with `setsid --fork`
# and waits until `docker info` succeeds.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

NIX_PROFILE_SH="$HOME/.nix-profile/etc/profile.d/nix.sh"

# 1. devbox.json uses `env_from: .env`, so the file must exist. Seed it from the
#    committed example (empty placeholders; real secrets are injected as Cloud
#    Agent secrets / env vars, never committed).
if [ ! -f .env ]; then
  echo "install: creating .env from .env.example"
  cp .env.example .env
fi

# 2. System-wide Nix config: enable flakes (devbox resolves flake refs such as
#    github:vymarkov/nvim) and disable the build sandbox, which needs privileges
#    unavailable to a single-user store inside the container.
if [ ! -f /etc/nix/nix.conf ] || ! grep -q "experimental-features" /etc/nix/nix.conf 2>/dev/null; then
  echo "install: writing /etc/nix/nix.conf"
  sudo mkdir -p /etc/nix
  sudo tee /etc/nix/nix.conf >/dev/null <<'EOF'
experimental-features = nix-command flakes
sandbox = false
EOF
fi

# 3. Install single-user Nix if missing. Runs as the current (non-root) user so
#    the /nix store is owned by that user; the installer uses sudo only to create
#    and chown /nix.
if [ ! -e "$NIX_PROFILE_SH" ]; then
  echo "install: installing single-user Nix"
  curl -fsSL https://nixos.org/nix/install -o /tmp/nix-install.sh
  sh /tmp/nix-install.sh --no-daemon
fi

# 4. Make Nix available to every shell (login, interactive non-login, and this
#    script), not just login shells. The upstream single-user installer only
#    touches ~/.profile, so add a system-wide snippet pointing at the absolute
#    profile path (resolved now, at install time).
if [ ! -e /etc/profile.d/nix-single-user.sh ]; then
  echo "install: adding system-wide Nix profile snippet"
  sudo tee /etc/profile.d/nix-single-user.sh >/dev/null <<EOF
# Single-user Nix (installed by k8s-homelab .cursor/install.sh)
if [ -e "$NIX_PROFILE_SH" ]; then
  . "$NIX_PROFILE_SH"
fi
EOF
fi
if ! grep -q "nix-single-user.sh" /etc/bash.bashrc 2>/dev/null; then
  echo '[ -e /etc/profile.d/nix-single-user.sh ] && . /etc/profile.d/nix-single-user.sh' \
    | sudo tee -a /etc/bash.bashrc >/dev/null
fi

# 5. Load Nix into this shell.
# shellcheck disable=SC1090
. "$NIX_PROFILE_SH"

# 6. Install the devbox CLI if missing.
if ! command -v devbox >/dev/null 2>&1; then
  echo "install: installing devbox CLI"
  curl -fsSL https://get.jetify.com/devbox | FORCE=1 bash
fi

# 7. Materialize the pinned toolchain. Idempotent by design.
echo "install: running devbox install"
export DEVBOX_NO_PROMPT=1
devbox install

# 8. Docker Engine (dockerd). The nix `docker-client` package is CLI-only;
#    the engine comes from Ubuntu's docker.io. No systemd start here.
if ! command -v dockerd >/dev/null 2>&1; then
  echo "install: installing docker.io + iptables"
  sudo apt-get update -qq
  sudo DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
    docker.io iptables ca-certificates
fi
sudo usermod -aG docker "$(id -un)" 2>/dev/null || true
echo "install: dockerd=$(command -v dockerd) (started by .cursor/start-docker.sh on boot)"

# 9. Personal dotfiles (https://github.com/vymarkov/dotfiles).
#    repositoryDependencies only expands the GitHub token — it does not clone.
#    README says ./setup.sh; the tree currently ships install.sh (GNU Stow +
#    nvim submodule). No flake/Nix is required for that path; apt stow is.
#    Idempotent: fetch/pull if the clone exists; stow / ln -sfn restow safely.
DOTFILES_DIR="${DOTFILES_DIR:-$HOME/dotfiles}"
DOTFILES_URL="https://github.com/vymarkov/dotfiles.git"
if ! command -v stow >/dev/null 2>&1; then
  echo "install: installing GNU stow"
  sudo apt-get update -qq
  sudo DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends stow
fi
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
