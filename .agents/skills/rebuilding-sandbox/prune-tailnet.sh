#!/usr/bin/env bash
# Frees an environment's tailnet names after a rebuild. The old cluster's
# Tailscale proxies stay on the tailnet as offline devices named <app>-<env>,
# so the new proxies register as <app>-<env>-1 and `just provision` waits on a
# name nobody serves.
#
# Usage: <client id and secret on stdin, one per line> | prune-tailnet.sh <env> [--apply]
# Without --apply it only prints the plan.
#   delete  offline <app>-<env> and <app>-<env>-N devices
#   rename  online <app>-<env>-N to <app>-<env> when no online <app>-<env> is left
# N is one digit, so env "sandbox" never matches "<app>-homelab-sandbox-101".
set +x
set -euo pipefail

env_name=${1:?usage: prune-tailnet.sh <env> [--apply]}
apply=${2:-}
[[ $env_name =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ ]] || { echo "bad env name: $env_name" >&2; exit 1; }

mapfile -t credentials
[[ ${#credentials[@]} == 2 && ${credentials[0]} && ${credentials[1]} ]] ||
  { echo 'Tailscale OAuth: pass the client ID and secret on stdin, one per line.' >&2; exit 1; }

token=$(curl --disable --fail --silent --show-error --max-time 15 \
    --data-urlencode 'grant_type=client_credentials' \
    --data-urlencode 'client_id@/dev/fd/3' \
    --data-urlencode 'client_secret@/dev/fd/4' \
    https://api.tailscale.com/api/v2/oauth/token \
    3< <(printf '%s' "${credentials[0]}") 4< <(printf '%s' "${credentials[1]}") \
  | mise exec -- yq -p json -r '.access_token')
[[ $token && $token != null ]] || { echo 'Tailscale OAuth: no access token.' >&2; exit 1; }

# The token goes in a header file, never in argv.
api() { curl --disable --fail --silent --show-error --max-time 15 \
  --header @<(printf 'Authorization: Bearer %s\n' "$token") "$@"; }

# id <TAB> FQDN <TAB> online, for every <app>-<env>[-N] device.
devices=$(api 'https://api.tailscale.com/api/v2/tailnet/-/devices?fields=all' \
  | ENV_RE="^[a-z0-9-]+-${env_name}(-[1-9])?\\." mise exec -- yq -p json -r \
    '.devices[] | select(.name | test(strenv(ENV_RE))) | [.id, .name, (.connectedToControl | tostring)] | @tsv')

stale=$(awk -F'\t' '$3 != "true"' <<<"$devices")
online=$(awk -F'\t' '$3 == "true"' <<<"$devices")
renames=$(awk -F'\t' -v env="$env_name" '
  { plain = $2; sub("-" env "-[1-9][.]", "-" env ".", plain) }
  plain == $2 { taken[plain] = 1; next }
  { want[$1] = plain; from[$1] = $2 }
  END { for (id in want) if (!(want[id] in taken)) print id "\t" from[id] "\t" want[id] }
' <<<"$online")

while IFS=$'\t' read -r id name _; do
  [[ $id ]] || continue
  if [[ $apply == --apply ]]; then
    api -X DELETE "https://api.tailscale.com/api/v2/device/$id" -o /dev/null
    echo "deleted $name"
  else
    echo "would delete $name (offline)"
  fi
done <<<"$stale"

while IFS=$'\t' read -r id from to; do
  [[ $id ]] || continue
  if [[ $apply == --apply ]]; then
    printf '{"name":"%s"}' "$to" | api -X POST -H 'Content-Type: application/json' --data @- \
      "https://api.tailscale.com/api/v2/device/$id/name" -o /dev/null
    echo "renamed $from -> $to"
  else
    echo "would rename $from -> $to"
  fi
done <<<"$renames"

[[ $stale || $renames ]] || echo "tailnet clean for $env_name"
