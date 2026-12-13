#!/usr/bin/env bash
# Fixture tests for .agents/skills/setup-cluster/check-tailscale-oauth.sh.
# A PATH shim stands in for curl: it fails when the secret shows up in its
# argv, reads the `client_id@FILE` and `client_secret@FILE` arguments the way
# curl does and fails when either holds the other value (swapped descriptors)
# or when either argument is missing (the guard changed how it passes them, so
# the swap check would silently stop checking), and prints the token response
# the case sets.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
guard="$root/.agents/skills/setup-cluster/check-tailscale-oauth.sh"
secret='tskey-client-fixture-s3cr3t'
client_id='client-id'
shim=$(mktemp -d)
trap 'rm -rf "$shim"' EXIT
cat >"$shim/curl" <<'SHIM'
#!/usr/bin/env bash
seen_id=0 seen_secret=0
for a in "$@"; do
  [[ $a == *s3cr3t* ]] && { echo 'secret in curl argv' >&2; exit 99; }
  case $a in
    client_id@*) seen_id=1; [[ $(cat "${a#*@}") == "$FIXTURE_ID" ]] || { echo 'curl read the wrong client_id' >&2; exit 98; } ;;
    client_secret@*) seen_secret=1; [[ $(cat "${a#*@}") == "$FIXTURE_SECRET" ]] || { echo 'curl read the wrong client_secret' >&2; exit 98; } ;;
  esac
done
((seen_id && seen_secret)) || { echo 'expected client_id@ and client_secret@' >&2; exit 97; }
[[ -n ${FIXTURE_RESPONSE:-} ]] || exit 22
printf '%s' "$FIXTURE_RESPONSE"
SHIM
chmod +x "$shim/curl"
failed=0

# run_case <name> <expected-exit> <response JSON, "" for a failed request> [stdin]
run_case() {
  local name=$1 want=$2 response=$3 input=${4:-$client_id$'\n'"$secret"} out got=0
  out=$(PATH="$shim:$PATH" FIXTURE_RESPONSE=$response FIXTURE_ID=$client_id FIXTURE_SECRET=$secret bash "$guard" <<<"$input" 2>&1) || got=$?
  if [[ $out == *s3cr3t* ]]; then echo "FAIL: $name (secret in output)"; failed=1; return; fi
  if [[ $out == *'curl read the wrong'* ]]; then echo "FAIL: $name (credentials reached curl swapped)"; failed=1; return; fi
  if [[ $out == *'expected client_id@ and client_secret@'* ]]; then echo "FAIL: $name (guard no longer passes both credentials as name@file)"; failed=1; return; fi
  if [[ $got -eq $want ]]; then echo "ok: $name"; else echo "FAIL: $name (want exit $want, got $got: $out)"; failed=1; fi
}

granted() { printf '{"access_token":"%s","scope":"%s","tags":"%s"}' "$1" "$2" "$3"; }

run_case granted 0 "$(granted tok 'devices:core oauth_keys auth_keys' tag:k8s-operator)"
run_case scope_missing 1 "$(granted tok 'devices:core auth_keys' tag:k8s-operator)"
run_case wrong_tag 1 "$(granted tok 'devices:core auth_keys oauth_keys' tag:k8s)"
run_case empty_token 1 "$(granted '' 'devices:core auth_keys oauth_keys' tag:k8s-operator)"
run_case request_failed 1 ''
run_case placeholder_input 1 "$(granted tok 'devices:core auth_keys oauth_keys' tag:k8s-operator)" $'CHANGE_ME\nCHANGE_ME'

exit "$failed"
