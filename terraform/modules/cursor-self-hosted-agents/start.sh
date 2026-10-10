#!/usr/bin/env bash
# Cursor My Machines worker bootstrap (ADR-010)
# Idempotent: clones or fast-forwards workspace + dotfiles, restows dotfiles,
# pre-builds the Devbox project profile, then exec's the agent worker in the
# foreground.
#
# Runs as `node` (uid 1000), not root: the StatefulSet's pod securityContext
# sets run_as_user/run_as_group = 1000 (see main.tf). dockerd itself still
# starts as root — docker-init.sh (this container's `command`, from the
# docker-in-docker Feature) sudo-escalates just the dockerd/containerd
# startup when invoked as a non-root user, then `exec`s this script (its
# `args`) as `node`. That keeps the single-user Nix store under /home/node
# and the Devbox project profile under this checkout's .devbox/ consistently
# owned by `node`, matching the devcontainer image (see
# .devcontainer/Dockerfile).

set -euo pipefail

WORKER_DIR="${WORKER_DIR:-/workspace}"
DOTFILES_DIR="${DOTFILES_DIR:-/dotfiles}"
HOME_DIR="${HOME:-/home/node}"
GIT_PAT="${GIT_PAT:?GIT_PAT is required}"
WORKER_NAME="${WORKER_NAME:-homelab-${HOSTNAME}}"
WORKER_DIR_URL="${WORKER_DIR_URL:-https://github.com/vymarkov/k8s-homelab.git}"
DOTFILES_URL="${DOTFILES_URL:-https://github.com/vymarkov/dotfiles.git}"

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
# Clone into a dir that may already exist (PVC subPath + ConfigMap start.sh
# mount makes /workspace non-empty, so bare `git clone <url> <dir>` fails).
clone_into() {
  local dest="$1"
  local url="$2"
  shift 2
  local tmp
  tmp="$(mktemp -d)"
  # shellcheck disable=SC2068
  git clone --depth 1 "$@" "${url}" "${tmp}/repo"
  tar -C "${tmp}/repo" -cf - . | tar -C "${dest}" -xf -
  rm -rf "${tmp}"
}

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
# 1. Configure git to use the PAT (before any clone/fetch)
# ---------------------------------------------------------------------------
mkdir -p "${HOME_DIR}"
git config --global --add safe.directory "${WORKER_DIR}"
git config --global --add safe.directory "${DOTFILES_DIR}"
git config --global credential.helper store
printf 'https://x-access-token:%s@github.com\n' "${GIT_PAT}" >"${HOME_DIR}/.git-credentials"
chmod 600 "${HOME_DIR}/.git-credentials"
# Defensive fallback only: this script normally runs as `node` (HOME_DIR ==
# $HOME already), per main.tf's pod securityContext. Keeps credentials
# discoverable if this script is ever invoked as root directly instead
# (bypassing docker-init.sh's privilege drop).
if [ "$(id -u)" -eq 0 ] && [ "${HOME_DIR}" != "${HOME:-}" ]; then
  mkdir -p "${HOME:-/root}"
  cp "${HOME_DIR}/.git-credentials" "${HOME:-/root}/.git-credentials"
  chmod 600 "${HOME:-/root}/.git-credentials"
  git config --global credential.helper store
fi

# ---------------------------------------------------------------------------
# 2. Clone / fast-forward workspace repo
# ---------------------------------------------------------------------------
mkdir -p "${WORKER_DIR}"
if [ -d "${WORKER_DIR}/.git" ]; then
  echo "Fetching workspace (fast-forward)..."
  cd "${WORKER_DIR}"
  git fetch origin
  git reset --hard "origin/$(git rev-parse --abbrev-ref HEAD)"
else
  echo "Cloning workspace..."
  clone_into "${WORKER_DIR}" "${WORKER_DIR_URL}"
fi

# ---------------------------------------------------------------------------
# 2b. Pre-build the Devbox project profile so plain shells (not only
#     `devbox run -- …`) get k3d/kubectl/yq/gh on PATH via the .bashrc/.zshrc
#     snippet baked into the devcontainer image (see .devcontainer/Dockerfile).
#     Packages are already in /nix/store from the image build (ADR-011), so
#     this just materializes the project's profile symlink — no network.
# ---------------------------------------------------------------------------
if [ -f "${WORKER_DIR}/devbox.json" ] && command -v devbox >/dev/null 2>&1; then
  echo "Pre-building the Devbox project profile..."
  (
    cd "${WORKER_DIR}"
    [ -f .env ] || cp .env.example .env
    devbox install
  ) || echo "WARNING: devbox install failed; bare just/k3d/kubectl may be unavailable until a manual 'devbox run' succeeds"
fi

# ---------------------------------------------------------------------------
# 3. Clone / fast-forward dotfiles repo (recurse submodules)
# ---------------------------------------------------------------------------
mkdir -p "${DOTFILES_DIR}"
if [ -d "${DOTFILES_DIR}/.git" ]; then
  echo "Fetching dotfiles (fast-forward)..."
  cd "${DOTFILES_DIR}"
  git fetch origin --tags
  git pull --ff-only --recurse-submodules
else
  echo "Cloning dotfiles..."
  clone_into "${DOTFILES_DIR}" "${DOTFILES_URL}" --recurse-submodules
fi

# ---------------------------------------------------------------------------
# 4. Setup dotfiles as the node user (GNU Stow)
# ---------------------------------------------------------------------------
if [ -d "${DOTFILES_DIR}" ]; then
  echo "Restowing dotfiles as node..."
  cd "${DOTFILES_DIR}"
  if [ -f "setup.sh" ]; then
    HOME="${HOME_DIR}" bash setup.sh
  elif [ -f "install.sh" ]; then
    HOME="${HOME_DIR}" bash install.sh
  else
    HOME="${HOME_DIR}" stow --dir=. --target="${HOME_DIR}" node
  fi
fi

# ---------------------------------------------------------------------------
# 5. Start the Cursor agent worker in the foreground
# ---------------------------------------------------------------------------
echo "Starting Cursor agent worker: ${WORKER_NAME}"
exec cursor-agent worker start --name "${WORKER_NAME}" --worker-dir "${WORKER_DIR}"
