#!/usr/bin/env bash
# Poll Mailpit for a Pocket ID "Login Code" mail and print only the code.
# Usage:
#   scripts/mailpit-otp.sh [--purge] [--url URL] [--timeout SEC] <email>
# Env: MAILPIT_URL (default http://127.0.0.1:8025), MAILPIT_TIMEOUT (default 60)
# Browser OTP flow (purge, request in-session, poll): docs/testing/ui-checks.md
#
# Only a mail To:<email>, subject Login Code, Created at/after this
# invocation (minus 5s skew), with a /lc/<code> link counts. Older or
# unrelated messages are ignored; there is no 6-char fallback extract.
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

# 5s skew: Created can land just before this process starts.
since_epoch="$(python3 -c 'import time; print(int(time.time()) - 5)')"
query="to:${email} subject:\"Login Code\""
deadline=$((SECONDS + timeout_sec))
code=""
pick_id=""
pick_rc=0

pick_message_id() {
  python3 -c '
import json, sys
from datetime import datetime, timezone
email = sys.argv[1].strip().lower()
since = int(sys.argv[2])
data = json.load(sys.stdin)
msgs = data.get("messages") or []

def created_epoch(m):
    raw = m.get("Created") or m.get("Date") or ""
    if not raw:
        return None
    raw = str(raw).replace("Z", "+00:00")
    try:
        dt = datetime.fromisoformat(raw)
    except ValueError:
        return None
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=timezone.utc)
    return int(dt.timestamp())

def recipients(m):
    out = []
    for key in ("To", "Cc"):
        for item in m.get(key) or []:
            if isinstance(item, dict):
                addr = (item.get("Address") or "").strip().lower()
            else:
                addr = str(item).strip().lower()
            if addr:
                out.append(addr)
    return out

chosen_id = ""
chosen_created = -1
for m in msgs:
    if email not in recipients(m):
        continue
    if (m.get("Subject") or "").strip() != "Login Code":
        continue
    created = created_epoch(m)
    if created is None or created < since:
        continue
    if created >= chosen_created:
        chosen_id = m.get("ID") or ""
        chosen_created = created
if not chosen_id:
    sys.exit(2)
print(chosen_id)
' "$email" "$since_epoch"
}

extract_lc() {
  python3 -c '
import json, re, sys
email = sys.argv[1].strip().lower()
msg = json.load(sys.stdin)
recips = []
for key in ("To", "Cc"):
    for item in msg.get(key) or []:
        if isinstance(item, dict):
            addr = (item.get("Address") or "").strip().lower()
        else:
            addr = str(item).strip().lower()
        if addr:
            recips.append(addr)
if email not in recips:
    sys.exit(3)
if (msg.get("Subject") or "").strip() != "Login Code":
    sys.exit(3)
blob = "\n".join([msg.get("Text") or "", msg.get("HTML") or ""])
m = re.search(r"/lc/([A-Za-z0-9]{6,12})\b", blob)
if not m:
    sys.exit(4)
print(m.group(1))
' "$email"
}

while ((SECONDS < deadline)); do
  search_json="$(curl -fsS -G "${mailpit_url}/api/v1/search" --data-urlencode "query=${query}")"
  pick_id=""
  pick_rc=0
  set +e
  pick_id="$(pick_message_id <<<"$search_json")"
  pick_rc=$?
  set -e
  if [[ "$pick_rc" -eq 0 && -n "$pick_id" ]]; then
    body="$(curl -fsS "${mailpit_url}/api/v1/message/${pick_id}")"
    set +e
    code="$(extract_lc <<<"$body")"
    extract_rc=$?
    set -e
    if [[ "$extract_rc" -eq 0 && -n "$code" ]]; then
      break
    fi
    if [[ "$extract_rc" -eq 4 ]]; then
      echo "Login Code mail for ${email} has no /lc/<code> link (refusing fallback extract)" >&2
      exit 1
    fi
    code=""
  fi
  sleep 1
done

if [[ -z "$code" ]]; then
  echo "No Login Code mail for ${email} after this request (within ${timeout_sec}s). Purge first; do not reuse older mail." >&2
  exit 1
fi

printf '%s\n' "$code"

# DELETE /api/v1/search needs query in the URL (-G). Body form-encoding returns 400.
curl -fsS -G -X DELETE "${mailpit_url}/api/v1/search" --data-urlencode "query=${query}" >/dev/null
