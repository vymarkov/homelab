#!/usr/bin/env bash
set -euo pipefail

# ── Parameters (injected by devcontainer CLI) ──────────────────────────
# Option id devbox_version → env var DEVBOX_VERSION (see containers.dev option resolution).
VERSION="${DEVBOX_VERSION:?devbox_version must be set via the feature options}"

# ── Detect architecture ────────────────────────────────────────────────
ARCH_RAW="$(uname -m)"
case "${ARCH_RAW}" in
  x86_64)  ARCH="amd64" ;;
  aarch64) ARCH="arm64" ;;
  *)
    echo "ERROR: unsupported architecture: ${ARCH_RAW}" >&2
    exit 1
    ;;
esac

BINARY_NAME="devbox_${VERSION}_linux_${ARCH}.tar.gz"
RELEASE_URL="https://github.com/jetify-com/devbox/releases/download/${VERSION}/${BINARY_NAME}"

# ── Idempotency: skip if the right version is already installed ────────
if command -v devbox &>/dev/null; then
  INSTALLED_VERSION="$(devbox version 2>/dev/null | head -1 | tr -d '[:space:]' || true)"
  if [ "${INSTALLED_VERSION}" = "${VERSION}" ]; then
    echo "devbox ${VERSION} already installed — skipping."
    exit 0
  fi
  echo "devbox ${INSTALLED_VERSION} found (expected ${VERSION}) — reinstalling."
fi

# ── Download ───────────────────────────────────────────────────────────
TMPDIR_INSTALL="$(mktemp -d)"
trap 'rm -rf "${TMPDIR_INSTALL}"' EXIT

curl -fsSL "${RELEASE_URL}" -o "${TMPDIR_INSTALL}/${BINARY_NAME}"

# ── Verify checksum (if provided) ──────────────────────────────────────
case "${ARCH}" in
  amd64) EXPECTED="${SHA256_AMD64:-}" ;;
  arm64) EXPECTED="${SHA256_ARM64:-}" ;;
  *) EXPECTED="" ;;
esac
if [ -n "${EXPECTED}" ]; then
  ACTUAL="$(sha256sum "${TMPDIR_INSTALL}/${BINARY_NAME}" | awk '{print $1}')"
  if [ "${ACTUAL}" != "${EXPECTED}" ]; then
    echo "ERROR: checksum mismatch for ${BINARY_NAME}" >&2
    echo "  expected: ${EXPECTED}" >&2
    echo "  actual:   ${ACTUAL}" >&2
    exit 1
  fi
  echo "Checksum verified ✓"
fi

# ── Install ────────────────────────────────────────────────────────────
tar -xzf "${TMPDIR_INSTALL}/${BINARY_NAME}" -C "${TMPDIR_INSTALL}"
install -m 0755 "${TMPDIR_INSTALL}/devbox" /usr/local/bin/devbox
INSTALLED="$(devbox version 2>/dev/null | head -1 | tr -d '[:space:]')"
if [ "${INSTALLED}" != "${VERSION}" ]; then
  echo "ERROR: installed devbox ${INSTALLED}, expected ${VERSION}" >&2
  exit 1
fi
echo "devbox ${INSTALLED} verified"
echo "devbox ${VERSION} installed to /usr/local/bin/devbox"

# ── Optional bake: devbox.json copied into the image by the Dockerfile ─
# Features run after the Dockerfile, so this is the earliest point where both
# the devbox binary and /tmp/devbox-bake/devbox.json exist in the image.
if [ -f /tmp/devbox-bake/devbox.json ]; then
  echo "Running devbox install bake in /tmp/devbox-bake..."
  chown -R node:node /tmp/devbox-bake
  install -d -o node -g node /home/node/.cache /home/node/.config /home/node/.cache/jetify /home/node/.cache/jetify/auth
  su -s /bin/bash node -c 'set -eux; export XDG_CACHE_HOME=/tmp/devbox-bake/.cache XDG_CONFIG_HOME=/tmp/devbox-bake/.config; mkdir -p "$XDG_CACHE_HOME" "$XDG_CONFIG_HOME"; source "$HOME/.nix-profile/etc/profile.d/nix.sh"; cd /tmp/devbox-bake; cp -f .env.example .env; devbox install'
  echo "devbox install bake complete."
fi
