#!/bin/sh
# Decode base64 K8S_CONFIG env var and write kubeconfig file
# Usage: decode-kubeconfig.sh [DEST_PATH]
set -eu

usage() {
  echo "Usage: $0 [DEST_PATH]" >&2
  echo "If DEST_PATH is omitted, uses KUBECONFIG if set, else $HOME/.kube/config" >&2
  exit 2
}

if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
  usage
fi

# Ensure K8S_CONFIG is set
if [ -z "${K8S_CONFIG:-}" ]; then
  echo "Error: K8S_CONFIG environment variable is not set or empty" >&2
  exit 1
fi

# Determine destination path
if [ -n "${1:-}" ]; then
  dest=$1
elif [ -n "${KUBECONFIG:-}" ]; then
  dest=$KUBECONFIG
else
  dest="$HOME/.kube/config"
fi

# Create parent dir
mkdir -p "$(dirname "$dest")"

# Create a temporary file in the same directory for atomic write
if tmpfile=$(mktemp "${dest}.tmp.XXXXXX" 2>/dev/null); then
  :
else
  tmpfile="$(dirname "$dest")/.$(basename "$dest").tmp.$$"
  trap 'rm -f "$tmpfile"' EXIT
fi

# Attempt to base64-decode using common flags
if printf '%s' "$K8S_CONFIG" | base64 --decode >"$tmpfile" 2>/dev/null; then
  :
elif printf '%s' "$K8S_CONFIG" | base64 -d >"$tmpfile" 2>/dev/null; then
  :
else
  echo "Error: failed to base64-decode K8S_CONFIG" >&2
  rm -f "$tmpfile" || true
  exit 1
fi

# Set secure permissions and move into place
chmod 600 "$tmpfile"
mv "$tmpfile" "$dest"
# Clear trap if set
trap - EXIT

echo "Wrote kubeconfig to $dest"
