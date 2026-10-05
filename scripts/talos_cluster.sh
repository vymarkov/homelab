#!/usr/bin/env bash
# Create, inspect, or destroy the local Talos cluster used to test terraform/.
# General local Kubernetes is `just k3d-up`. See docs/talos-dev-cluster.md.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${TALOS_CLUSTER_CONFIG:-${ROOT}/talos/cluster.yaml}"

usage() {
  cat <<EOF
Usage: $0 <up|down|status|env>

  up      Create the local Talos cluster (docker), write kubeconfig, label nodes
  down    Destroy the cluster and remove generated kubeconfig/talosconfig
  status  Show cluster and node status
  env     Print export lines for TALOSCONFIG, KUBECONFIG, KUBE_CONFIG_PATH

Config: ${CONFIG}
Docs:   docs/talos-dev-cluster.md
EOF
}

die() {
  echo "Error: $*" >&2
  exit 1
}

# Run a pinned tool from devbox when we are not already inside a shell.
run_tool() {
  local bin="$1"
  shift
  if command -v "$bin" >/dev/null 2>&1; then
    "$bin" "$@"
  elif command -v devbox >/dev/null 2>&1; then
    (cd "$ROOT" && devbox run -- "$bin" "$@")
  else
    die "$bin not found. Enter a devbox shell (talosctl, kubectl, yq are in devbox.json) or install them."
  fi
}

require_docker() {
  command -v docker >/dev/null 2>&1 || die "docker is required (Docker Engine or Docker Desktop). The devcontainer includes Docker-in-Docker."
  docker info >/dev/null 2>&1 || die "cannot talk to the Docker daemon. Is it running?"
}

cfg() {
  local expr="$1"
  run_tool yq e "$expr" "$CONFIG"
}

load_config() {
  [[ -f "$CONFIG" ]] || die "cluster config not found: $CONFIG"

  CLUSTER_NAME="$(cfg '.cluster_name')"
  KUBECONFIG_PATH="$(cfg '.kubeconfig_path')"
  TALOSCONFIG_PATH="$(cfg '.talosconfig_path')"
  STATE_DIR="$(cfg '.state_dir')"
  WORKERS="$(cfg '.workers')"
  SUBNET="$(cfg '.subnet')"
  CPUS_CP="$(cfg '.cpus_controlplanes')"
  CPUS_WK="$(cfg '.cpus_workers')"
  MEM_CP="$(cfg '.memory_controlplanes')"
  MEM_WK="$(cfg '.memory_workers')"
  INSTALL_LOCAL_PATH="$(cfg '.install_local_path_provisioner')"
  LOCAL_PATH_MANIFEST="$(cfg '.local_path_provisioner_manifest')"
  LABEL_LONGHORN="$(cfg '.label_longhorn_nodes')"

  [[ -n "$CLUSTER_NAME" && "$CLUSTER_NAME" != "null" ]] || die "cluster_name missing in $CONFIG"

  # Paths in cluster.yaml are relative to talos/.
  local talos_dir
  talos_dir="$(cd "$(dirname "$CONFIG")" && pwd)"
  [[ "$KUBECONFIG_PATH" = /* ]] || KUBECONFIG_PATH="${talos_dir}/${KUBECONFIG_PATH#./}"
  [[ "$TALOSCONFIG_PATH" = /* ]] || TALOSCONFIG_PATH="${talos_dir}/${TALOSCONFIG_PATH#./}"
  [[ "$STATE_DIR" = /* ]] || STATE_DIR="${talos_dir}/${STATE_DIR#./}"
}

cluster_exists() {
  local output
  output="$(run_tool talosctl cluster show --name "$CLUSTER_NAME" --state "$STATE_DIR" 2>/dev/null)" || return 1

  # talosctl 1.13.x can exit 0 with an empty NODES table when no cluster/state
  # is present (e.g. after a partial destroy or on a fresh state dir), so exit
  # code alone is not reliable evidence of a cluster. Require at least one
  # real node row under the "NAME  TYPE  IP  ..." header.
  local node_rows
  node_rows="$(printf '%s\n' "$output" | awk '/^NAME[[:space:]]+TYPE[[:space:]]+IP/{found=1; next} found && NF{print}')"
  [[ -n "$node_rows" ]] || return 1

  # Cross-check against Docker: the docker provisioner names node containers
  # "<cluster>-<role>-<n>", so a real cluster must have at least one matching
  # container (running or not) in addition to a non-empty talosctl table.
  if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
    docker ps -a --filter "name=^${CLUSTER_NAME}-" --format '{{.Names}}' 2>/dev/null | grep -q . || return 1
  fi

  return 0
}

print_env() {
  printf 'export TALOSCONFIG=%q\n' "$TALOSCONFIG_PATH"
  printf 'export KUBECONFIG=%q\n' "$KUBECONFIG_PATH"
  printf 'export KUBE_CONFIG_PATH=%q\n' "$KUBECONFIG_PATH"
}

wait_for_nodes() {
  local i
  export KUBECONFIG="$KUBECONFIG_PATH"
  for i in $(seq 1 36); do
    if run_tool kubectl get nodes --no-headers 2>/dev/null | grep -q " Ready"; then
      echo "Nodes are ready"
      run_tool kubectl get nodes
      return 0
    fi
    echo "Waiting for nodes to be ready... ($i/36)"
    sleep 5
  done
  die "timed out waiting for nodes to become Ready"
}

label_longhorn_nodes() {
  export KUBECONFIG="$KUBECONFIG_PATH"
  local nodes
  nodes="$(run_tool kubectl get nodes -l '!node-role.kubernetes.io/control-plane' -o name 2>/dev/null || true)"
  if [[ -z "$nodes" ]]; then
    echo "No worker nodes found; labeling all nodes for Longhorn selectors"
    nodes="$(run_tool kubectl get nodes -o name)"
  fi
  local node
  while IFS= read -r node; do
    [[ -n "$node" ]] || continue
    run_tool kubectl label "$node" \
      longhorn.io/node=true \
      node.longhorn.io/create-default-disk=true \
      --overwrite
  done <<<"$nodes"
}

install_local_path() {
  export KUBECONFIG="$KUBECONFIG_PATH"
  echo "Installing local-path-provisioner from $LOCAL_PATH_MANIFEST"
  run_tool kubectl apply -f "$LOCAL_PATH_MANIFEST"
  # Make it the default StorageClass so PVC charts bind without Longhorn.
  if run_tool kubectl get storageclass local-path >/dev/null 2>&1; then
    run_tool kubectl patch storageclass local-path \
      -p '{"metadata":{"annotations":{"storageclass.kubernetes.io/is-default-class":"true"}}}'
  fi
}

cmd_up() {
  require_docker
  mkdir -p "$STATE_DIR"

  if cluster_exists; then
    echo "Cluster ${CLUSTER_NAME} already exists; skipping create"
  else
    echo "Creating Talos cluster ${CLUSTER_NAME} (docker provisioner)"
    # Point generated configs at talos/ so we do not clobber ~/.kube/config
    # or ~/.talos/config used for other clusters.
    export TALOSCONFIG="$TALOSCONFIG_PATH"
    export KUBECONFIG="$KUBECONFIG_PATH"
    run_tool talosctl cluster create docker \
      --name "$CLUSTER_NAME" \
      --state "$STATE_DIR" \
      --workers "$WORKERS" \
      --subnet "$SUBNET" \
      --cpus-controlplanes "$CPUS_CP" \
      --cpus-workers "$CPUS_WK" \
      --memory-controlplanes "$MEM_CP" \
      --memory-workers "$MEM_WK" \
      --talosconfig-destination "$TALOSCONFIG_PATH"
  fi

  export TALOSCONFIG="$TALOSCONFIG_PATH"
  # `cluster create docker` only writes talosconfig (--talosconfig-destination);
  # it does not write a kubeconfig, so this second call is required. On
  # talosctl 1.13.x it fails with "nodes are not set for the command" unless
  # --nodes is passed explicitly (the generated talosconfig context has
  # endpoints but no default nodes). The docker provisioner always forwards
  # the controlplane's Talos API to 127.0.0.1, matching the endpoint already
  # in talosconfig, so target that.
  run_tool talosctl kubeconfig "$KUBECONFIG_PATH" --force --merge=false --nodes 127.0.0.1
  wait_for_nodes

  if [[ "$LABEL_LONGHORN" == "true" ]]; then
    label_longhorn_nodes
  fi
  if [[ "$INSTALL_LOCAL_PATH" == "true" ]]; then
    install_local_path
  fi

  echo
  echo "Cluster is up. Point Terraform at it with:"
  print_env
  echo
  echo "Then:  cp terraform-dev/terraform.tfvars.example terraform-dev/terraform.tfvars"
  echo "       terraform -chdir=terraform-dev init"
  echo "       terraform -chdir=terraform-dev plan"
  echo
  echo "Do not apply terraform/ (production pg backend) against this cluster."
}

cmd_down() {
  if cluster_exists; then
    require_docker
    echo "Destroying Talos cluster ${CLUSTER_NAME}"
    run_tool talosctl cluster destroy --name "$CLUSTER_NAME" --state "$STATE_DIR" --force
  else
    echo "Cluster ${CLUSTER_NAME} is not present"
  fi
  rm -f "$KUBECONFIG_PATH" "$TALOSCONFIG_PATH"
  echo "Removed generated kubeconfig/talosconfig (if any)"
}

cmd_status() {
  if cluster_exists; then
    run_tool talosctl cluster show --name "$CLUSTER_NAME" --state "$STATE_DIR"
  else
    echo "Cluster ${CLUSTER_NAME} is not present"
    exit 1
  fi
  if [[ -f "$KUBECONFIG_PATH" ]]; then
    export KUBECONFIG="$KUBECONFIG_PATH"
    echo
    run_tool kubectl get nodes -o wide
  fi
}

main() {
  local cmd="${1:-}"
  case "$cmd" in
    -h | --help | help) usage; exit 0 ;;
    up | down | status | env) ;;
    *) usage >&2; exit 2 ;;
  esac

  load_config

  case "$cmd" in
    up) cmd_up ;;
    down) cmd_down ;;
    status) cmd_status ;;
    env) print_env ;;
  esac
}

main "$@"
