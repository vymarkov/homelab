#!/usr/bin/env bash
# Poll Mailpit for a Pocket ID "Login Code" mail and print only the code.
# Usage:
#   scripts/mailpit-otp.sh [--purge] [--url URL] [--timeout SEC] <email>
# Env: MAILPIT_URL (default http://127.0.0.1:8025), MAILPIT_TIMEOUT (default 60)
# Browser OTP flow (purge, request in-session, poll): docs/testing/ui-checks.md
set -euo pipefail

usage() {
  echo "Usage: $0 [--purge] [--url URL] [--timeout SEC] <email>" >&2
  echo "Prints the Pocket ID login code only. --purge deletes all messages and exits." >&2
  exit 2
}

mailpit_url="${MAILPIT_URL:-http://127.0.0.1:8025}"
timeout_sec="${MAILPIT_TIMEOUT:-60}"
purge=0
email=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --purge)
      purge=1
      shift
      ;;
    --url)
      [[ $# -ge 2 ]] || usage
      mailpit_url="$2"
      shift 2
      ;;
    --timeout)
      [[ $# -ge 2 ]] || usage
      timeout_sec="$2"
      shift 2
      ;;
    -h | --help)
      usage
      ;;
    --)
      shift
      break
      ;;
    -*)
      usage
      ;;
    *)
      email="$1"
      shift
      ;;
  esac
done

if [[ $# -gt 0 && -z "$email" ]]; then
  email="$1"
fi

mailpit_url="${mailpit_url%/}"

if [[ "$purge" -eq 1 ]]; then
  curl -fsS -X DELETE "${mailpit_url}/api/v1/messages" >/dev/null
  exit 0
fi

if [[ -z "$email" ]]; then
  usage
fi

# Mailpit search: to: + subject (Pocket ID v2.15.0 title is exactly "Login Code").
query="to:${email} subject:\"Login Code\""
deadline=$((SECONDS + timeout_sec))
ids=""

while ((SECONDS < deadline)); do
  ids="$(
    curl -fsS -G "${mailpit_url}/api/v1/search" --data-urlencode "query=${query}" |
      python3 -c 'import json,sys; d=json.load(sys.stdin); print(" ".join(m.get("ID","") for m in d.get("messages") or []))'
  )"
  if [[ -n "${ids// /}" ]]; then
    break
  fi
  sleep 1
done

if [[ -z "${ids// /}" ]]; then
  echo "No Login Code mail for ${email} within ${timeout_sec}s" >&2
  exit 1
fi

code=""
for id in $ids; do
  [[ -n "$id" ]] || continue
  body="$(curl -fsS "${mailpit_url}/api/v1/message/${id}")"
  if code="$(
    python3 -c '
import json, re, sys
msg = json.load(sys.stdin)
parts = [msg.get("Text") or "", msg.get("HTML") or ""]
blob = "\n".join(parts)
m = re.search(r"/lc/([A-Za-z0-9]{6,12})\b", blob)
if m:
    print(m.group(1))
    sys.exit(0)
m = re.search(r"\b([A-Za-z0-9]{12})\b", blob)
if m:
    print(m.group(1))
    sys.exit(0)
m = re.search(r"\b([A-Za-z0-9]{6})\b", blob)
if m:
    print(m.group(1))
    sys.exit(0)
sys.exit(1)
' <<<"$body"
  )"; then
    break
  fi
done

if [[ -z "$code" ]]; then
  echo "Found mail but could not extract a login code" >&2
  exit 1
fi

printf '%s\n' "$code"

if [[ -n "$ids" ]]; then
  # DELETE /api/v1/search needs query in the URL (-G). Body form-encoding returns 400.
  curl -fsS -G -X DELETE "${mailpit_url}/api/v1/search" --data-urlencode "query=${query}" >/dev/null
fi
