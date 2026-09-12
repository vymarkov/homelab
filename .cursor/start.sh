#!/usr/bin/env bash
# Cloud Agent start hook: ensure the Nix daemon is running on every boot.
#
# The toolchain for this repo is provided by devbox, which is backed by Nix.
# Nix is installed by .cursor/install.sh in multi-user (daemon) mode. The daemon
# is a process, so it does not survive into a fresh boot from an environment
# build/snapshot and must be (re)started here. This script is idempotent: it
# no-ops when the daemon is already running and waits for the socket otherwise.
set -euo pipefail

NIXD_BIN="/usr/local/bin/determinate-nixd"
SOCKET="/nix/var/nix/daemon-socket/socket"
LOG="/tmp/determinate-nixd.log"

# Nix not installed yet (e.g. very first boot before install ran): nothing to do.
if [ ! -x "$NIXD_BIN" ]; then
  echo "start: Nix daemon binary not present yet; skipping (install will provision it)."
  exit 0
fi

# Already running?
if pgrep -f "determinate-nixd daemon" >/dev/null 2>&1 && [ -S "$SOCKET" ]; then
  echo "start: Nix daemon already running."
  exit 0
fi

echo "start: launching Nix daemon..."
sudo nohup "$NIXD_BIN" daemon >"$LOG" 2>&1 &

for _ in $(seq 1 60); do
  if [ -S "$SOCKET" ]; then
    echo "start: Nix daemon ready."
    exit 0
  fi
  sleep 1
done

echo "start: Nix daemon did not become ready in time; see $LOG" >&2
exit 1
