#!/usr/bin/env bash
# Start dockerd without systemd.
#
# Used as the Cloud Agent `start` hook (environment.json) and as a recovery
# helper. Idempotent: if `docker info` already talks to a daemon, exit 0.
#
# Cloud Agent VMs have no systemd and the boot runner reaps the `start`
# command's process group. `setsid --fork` puts dockerd in its own session so
# it survives after this script returns. Proven on the privileged Ubuntu
# Cloud Agent image (overlay2 + cgroup v2).
set -euo pipefail

LOG="${DOCKERD_LOG:-/tmp/dockerd.log}"
SOCK_PATH="/var/run/docker.sock"

log() { echo "start-docker: $*"; }

docker_ok() {
  docker info >/dev/null 2>&1
}

if docker_ok; then
  log "daemon already running"
  docker info | sed -n '1,25p'
  exit 0
fi

DOCKERD_BIN="$(command -v dockerd || true)"
if [[ -z "$DOCKERD_BIN" ]]; then
  log "dockerd is not installed."
  log "  Cloud Agent: dockerd comes from ghcr.io/vymarkov/k8s-homelab/devcontainer (not install.sh)."
  log "  DevContainer: use docker-outside-of-docker (host sock) and rebuild the container."
  log "  Host macOS/Windows: start Docker Desktop — this script cannot launch it."
  exit 1
fi

sudo_if() {
  if [[ "$(id -u)" -eq 0 ]]; then
    "$@"
  else
    sudo "$@"
  fi
}

log "starting $DOCKERD_BIN (no systemd)"

# DinD-style prep (same as the official docker-init.sh).
if [[ -d /sys/kernel/security ]] && ! mountpoint -q /sys/kernel/security; then
  sudo_if mount -t securityfs none /sys/kernel/security || \
    log "could not mount /sys/kernel/security (continuing)"
fi

if [[ -f /sys/fs/cgroup/cgroup.controllers ]]; then
  sudo_if mkdir -p /sys/fs/cgroup/init
  # Moving procs can fail if the root cgroup is busy; ignore.
  sudo_if sh -c 'xargs -rn1 < /sys/fs/cgroup/cgroup.procs > /sys/fs/cgroup/init/cgroup.procs || true'
  sudo_if sh -c 'sed -e "s/ / +/g" -e "s/^/+/" < /sys/fs/cgroup/cgroup.controllers > /sys/fs/cgroup/cgroup.subtree_control || true'
fi

sudo_if mkdir -p /var/lib/docker /var/run /run
sudo_if find /run /var/run -iname 'docker*.pid' -delete || true
sudo_if find /run /var/run -iname 'container*.pid' -delete || true

# New session: survives the Cloud Agent start-hook process-group reap.
sudo_if setsid --fork "$DOCKERD_BIN" --host="unix://${SOCK_PATH}" >>"$LOG" 2>&1

ok=0
for i in $(seq 1 30); do
  if [[ -S "$SOCK_PATH" ]]; then
    # Current login may not yet have the docker group; world-rw the socket
    # so `docker info` works immediately for the agent user and for
    # `devbox run -- docker`.
    sudo_if chmod 666 "$SOCK_PATH" || true
  fi
  if docker_ok; then
    ok=1
    log "daemon is up (attempt ${i})"
    break
  fi
  sleep 1
done

if [[ "$ok" -ne 1 ]]; then
  log "docker info still failing after 30s. Last log lines:"
  tail -n 80 "$LOG" >&2 || true
  exit 1
fi

docker info | sed -n '1,25p'
log "socket $(ls -l "$SOCK_PATH")"
