#!/usr/bin/env bash
set +x
set -euo pipefail

# Read the client ID and secret from stdin, one value per line.
mapfile -t credentials
if [[ ${#credentials[@]} != 2 ]] ||
   [[ ! ${credentials[0]} || ${credentials[0]} == null || ${credentials[0]} == CHANGE_ME ||
      ! ${credentials[1]} || ${credentials[1]} == null || ${credentials[1]} == CHANGE_ME ]]; then
  echo 'Tailscale OAuth: fill in both fields in the secret store.' >&2
  exit 1
fi

if ! curl --disable --fail --silent --show-error --connect-timeout 5 --max-time 15 \
    --data-urlencode 'grant_type=client_credentials' \
    --data-urlencode 'scope=devices:core auth_keys oauth_keys' \
    --data-urlencode 'tags=tag:k8s-operator' \
    --data-urlencode 'client_id@/dev/fd/3' \
    --data-urlencode 'client_secret@/dev/fd/4' \
    https://api.tailscale.com/api/v2/oauth/token \
    3< <(printf '%s' "${credentials[0]}") 4< <(printf '%s' "${credentials[1]}") \
    | mise exec -- yq -p json -e '
        (.access_token | (tag == "!!str" and length > 0)) and
        (.scope | split(" ") | sort | join(" ") == "auth_keys devices:core oauth_keys") and
        .tags == "tag:k8s-operator"
      ' >/dev/null; then
  echo 'Tailscale OAuth: check API connectivity, the stored client pair, Write scopes and tag:k8s-operator.' >&2
  exit 1
fi

echo 'Tailscale OAuth OK (devices:core, auth_keys, oauth_keys, tag:k8s-operator)'
