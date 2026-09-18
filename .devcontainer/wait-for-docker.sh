#!/usr/bin/env bash
# Block until `docker info` talks to a running engine.
# The docker-in-docker feature starts dockerd from /usr/local/share/docker-init.sh
# (entrypoint). That script backgrounds dockerd, so postCreate/postStart can
# race it — wait here instead of assuming the feature list is enough.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

log() { echo "wait-for-docker: $*"; }

docker_ok() {
  docker info >/dev/null 2>&1
}

if docker_ok; then
  log "daemon already running"
  docker info | sed -n '1,20p'
  exit 0
fi

for i in $(seq 1 45); do
  if docker_ok; then
    log "daemon is up (attempt ${i})"
    docker info | sed -n '1,20p'
    exit 0
  fi
  # Feature entrypoint did not come up in time — invoke it once.
  if [[ "$i" -eq 5 && -x /usr/local/share/docker-init.sh ]]; then
    log "invoking /usr/local/share/docker-init.sh"
    # docker-init.sh ends with exec "$@"; pass `true` so it returns.
    sudo /usr/local/share/docker-init.sh true || true
  fi
  sleep 1
done

# Do not fall back to .cursor/start-docker.sh here — that helper is for Cloud
# Agent / host Linux (environment.json `start`), not DevContainer DinD. Calling
# it from postStart caused permission failures (/tmp/dockerd.log) and aborted
# container bring-up when the DinD feature failed to start.

log "docker info still failing. Is the container privileged?" >&2
log "Need runArgs: [\"--init\", \"--privileged\"] and the docker-in-docker feature." >&2
log "For Cloud Agent / host dockerd, run: bash .cursor/start-docker.sh" >&2
exit 1
