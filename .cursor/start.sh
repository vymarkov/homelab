#!/usr/bin/env bash
# Ensure the Nix daemon is running.
#
# The toolchain for this repo is provided by devbox, which is backed by Nix.
# Nix is installed by .cursor/install.sh in multi-user (daemon) mode. The daemon
# is a process, so it does not survive into a fresh boot from an environment
# build/snapshot and must be (re)started here.
#
# Modes:
#   (no args)     foreground: exec the daemon so the `start` hook stays attached
#                 for the container's lifetime. This is required — if `start`
#                 returns, the runner reaps its process group and the daemon
#                 dies with it.
#   --background  launch the daemon, wait for readiness, then return. Used by
#                 install.sh so the (terminating) install phase can build
#                 derivations. Idempotent.
set -euo pipefail

MODE="${1:-foreground}"
NIXD_BIN="/usr/local/bin/determinate-nixd"
SOCKET="/nix/var/nix/daemon-socket/socket"
LOG="/tmp/determinate-nixd.log"

daemon_live() {
  [ -S "$SOCKET" ] || return 1
  # shellcheck disable=SC1091
  . /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh 2>/dev/null || true
  nix store info --store daemon >/dev/null 2>&1
}

wait_ready() {
  for _ in $(seq 1 60); do
    daemon_live && return 0
    sleep 1
  done
  return 1
}

# Nix not installed yet (e.g. very first boot before install ran).
if [ ! -x "$NIXD_BIN" ]; then
  echo "start: Nix daemon binary not present yet."
  [ "$MODE" = "--background" ] && exit 0
  # Keep the start hook attached so it isn't treated as a crash-looping service.
  exec sleep infinity
fi

if daemon_live; then
  echo "start: Nix daemon already running."
  [ "$MODE" = "--background" ] && exit 0
  # Daemon is already up (e.g. launched by install on a no-build boot); keep the
  # start hook attached without launching a second daemon.
  exec sleep infinity
fi

if [ "$MODE" = "--background" ]; then
  echo "start: launching Nix daemon (background)..."
  sudo nohup "$NIXD_BIN" daemon >"$LOG" 2>&1 &
  if wait_ready; then
    echo "start: Nix daemon ready."
    exit 0
  fi
  echo "start: Nix daemon did not become ready in time; see $LOG" >&2
  exit 1
fi

echo "start: launching Nix daemon (foreground)..."
exec sudo "$NIXD_BIN" daemon
