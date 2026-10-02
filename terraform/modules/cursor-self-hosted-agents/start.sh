#!/usr/bin/env bash
# Cursor My Machines worker bootstrap (ADR-010)
# Idempotent: clones or fast-forwards workspace + dotfiles, restows dotfiles,
# then exec's the agent worker in the foreground.

set -euo pipefail

WORKER_DIR="${WORKER_DIR:-/workspace}"
DOTFILES_DIR="${DOTFILES_DIR:-/dotfiles}"
HOME_DIR="${HOME:-/home/node}"
GIT_PAT="${GIT_PAT:?GIT_PAT is required}"
WORKER_NAME="${WORKER_NAME:-homelab-${HOSTNAME}}"
WORKER_DIR_URL="${WORKER_DIR_URL:-https://github.com/vymarkov/k8s-homelab.git}"
DOTFILES_URL="${DOTFILES_URL:-https://github.com/vymarkov/dotfiles.git}"

# ---------------------------------------------------------------------------
# 0. Optional: assert Docker is ready (docker-init.sh should have started it)
# ---------------------------------------------------------------------------
if ! docker info &>/dev/null; then
  echo "WARNING: docker info failed; waiting 5s and retrying..."
  sleep 5
  if ! docker info &>/dev/null; then
    echo "ERROR: Docker not ready after retry" >&2
    exit 1
  fi
fi
echo "Docker is ready"

# ---------------------------------------------------------------------------
# 1. Clone / fast-forward workspace repo
# ---------------------------------------------------------------------------
mkdir -p "${WORKER_DIR}"
if [ -d "${WORKER_DIR}/.git" ]; then
  echo "Fetching workspace (fast-forward)..."
  cd "${WORKER_DIR}"
  git fetch origin
  git reset --hard "origin/$(git rev-parse --abbrev-ref HEAD)"
else
  echo "Cloning workspace..."
  git clone --depth 1 "${WORKER_DIR_URL}" "${WORKER_DIR}"
fi

# ---------------------------------------------------------------------------
# 2. Clone / fast-forward dotfiles repo (recurse submodules)
# ---------------------------------------------------------------------------
mkdir -p "${DOTFILES_DIR}"
if [ -d "${DOTFILES_DIR}/.git" ]; then
  echo "Fetching dotfiles (fast-forward)..."
  cd "${DOTFILES_DIR}"
  git fetch origin --tags
  git pull --ff-only --recurse-submodules
else
  echo "Cloning dotfiles..."
  git clone --depth 1 --recurse-submodules "${DOTFILES_URL}" "${DOTFILES_DIR}"
fi

# ---------------------------------------------------------------------------
# 3. Setup dotfiles as the node user (GNU Stow)
# ---------------------------------------------------------------------------
if [ -d "${DOTFILES_DIR}" ]; then
  echo "Restowing dotfiles as node..."
  cd "${DOTFILES_DIR}"
  if [ -f "setup.sh" ]; then
    # shellcheck disable=SC2016
    HOME="${HOME_DIR}" bash setup.sh
  elif [ -f "install.sh" ]; then
    # shellcheck disable=SC2016
    HOME="${HOME_DIR}" bash install.sh
  else
    # Fallback: GNU Stow
    # shellcheck disable=SC2016
    HOME="${HOME_DIR}" stow --dir=. --target="${HOME_DIR}" node
  fi
fi

# ---------------------------------------------------------------------------
# 4. Configure git to use the PAT
# ---------------------------------------------------------------------------
git config --global credential.helper store
echo "https://${GIT_PAT}@github.com" >> "${HOME}/.git-credentials" 2>/dev/null || true

# ---------------------------------------------------------------------------
# 5. Start the Cursor agent worker in the foreground
# ---------------------------------------------------------------------------
echo "Starting Cursor agent worker: ${WORKER_NAME}"
exec cursor-agent worker start --name "${WORKER_NAME}" --worker-dir "${WORKER_DIR}"
