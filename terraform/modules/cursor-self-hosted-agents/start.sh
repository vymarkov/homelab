#!/usr/bin/env bash
# Cursor My Machines worker bootstrap (ADR-010)
# Idempotent: clones or fast-forwards workspace + dotfiles, restows dotfiles,
# installs the mise toolchain, then exec's the agent worker in the
# foreground.

set -euo pipefail

WORKER_DIR="${WORKER_DIR:-/workspace}"
DOTFILES_DIR="${DOTFILES_DIR:-/dotfiles}"
HOME_DIR="${HOME:-/home/node}"
GIT_PAT="${GIT_PAT:?GIT_PAT is required}"
WORKER_NAME="${WORKER_NAME:-homelab-${HOSTNAME}}"
WORKER_DIR_URL="${WORKER_DIR_URL:?WORKER_DIR_URL is required (config.workspace_repo_url)}"
# Empty (default) skips dotfiles: no owner-specific URL in the module.
DOTFILES_URL="${DOTFILES_URL:-}"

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
# Root may be the process user; keep credentials discoverable.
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
  branch="$(git rev-parse --abbrev-ref HEAD)"
  if git rev-parse --verify --quiet "refs/remotes/origin/${branch}" >/dev/null; then
    git reset --hard "origin/${branch}"
  else
    echo "origin/${branch} is gone; checking out the default branch..."
    git remote set-head origin --auto >/dev/null
    default="$(git symbolic-ref --short refs/remotes/origin/HEAD)"
    default="${default#origin/}"
    git checkout -B "${default}" "origin/${default}"
  fi
else
  echo "Cloning workspace..."
  clone_into "${WORKER_DIR}" "${WORKER_DIR_URL}"
fi

# Install the pinned toolchain (mise.toml / mise.lock in the workspace).
if [ -f "${WORKER_DIR}/mise.toml" ] && command -v mise >/dev/null 2>&1; then
  echo "Running mise install..."
  (
    cd "${WORKER_DIR}"
    [ -f .env ] || cp .env.example .env
    mise trust --yes mise.toml
    mise install --locked
  ) || echo "WARNING: mise install failed; just/k3d/kubectl may be unavailable until 'mise install' succeeds"
fi

if [ -n "${DOTFILES_URL}" ]; then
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
fi

# ---------------------------------------------------------------------------
# 5. Start the Cursor agent worker in the foreground
# ---------------------------------------------------------------------------
echo "Starting Cursor agent worker: ${WORKER_NAME}"
exec cursor-agent worker start --name "${WORKER_NAME}" --worker-dir "${WORKER_DIR}"
