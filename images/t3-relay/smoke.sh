#!/usr/bin/env bash
# ADR-038 smoke for the k3d T3 Connect relay. Run on a tailnet host with
# KUBECONFIG pointing at the k3d cluster (eval "$(just k3d-env)").
# Never prints tokens, codes, cookies or keys. Exit 0 only if every required
# check passes. Evidence (public values only) goes to $EVIDENCE_DIR.
#
# Env: T3_TEST_EMAIL (default t3-smoke@example.com; created for the run and
#        deleted at exit if it did not exist; an existing user is kept)
#      EVIDENCE_DIR (default artifacts/t3-relay)
#      T3_CLI_IMAGE (optional: branch-built CLI image; the just recipe fills it
#        in when t3-cli:<commit> exists)
set -euo pipefail

email="${T3_TEST_EMAIL:-t3-smoke@example.com}"
out="${EVIDENCE_DIR:-artifacts/t3-relay}"
mkdir -p "$out"
work=$(mktemp -d)
chmod 700 "$work"
created_uid=""
cleanup() {
  if [[ -n "$created_uid" ]]; then
    code=$(api -o /dev/null -w '%{http_code}' -X DELETE "$issuer/api/users/$created_uid" || true)
    echo "smoke user $email deleted: HTTP $code"
  fi
  rm -rf "$work"
}
trap cleanup EXIT
jar="$work/cookies"
fails=0
results=()

record() { # name status detail
  printf '%-28s %s %s\n' "$1" "$2" "${3:-}"
  results+=("$1=$2")
  [[ "$2" == PASS || "$2" == SKIP ]] || fails=$((fails + 1))
}
json() { python3 -c "import json,sys; d=json.load(open(sys.argv[1])); print(eval(sys.argv[2], {}, {'d': d}))" "$@"; }

cfg() { kubectl -n t3-relay get configmap t3-relay-config -o "jsonpath={.data.$1}"; }
origin=$(cfg RELAY_PUBLIC_ORIGIN)
issuer=$(cfg OIDC_ISSUER)
client=$(cfg OIDC_AUDIENCE)
# Evidence may be committed: never write the tailnet name (owner-specific, ADR-034).
tailnet=$(sed -E 's#^https://[^.]+\.([^.]+)\.ts\.net.*#\1#' <<<"$origin")
[[ "$tailnet" != "$origin" ]] || tailnet=""
scrub() { if [[ -n "$tailnet" ]]; then sed "s/$tailnet/<tailnet>/g"; else cat; fi; }
printf 'origin=%s\nissuer=%s\nclient_id=%s\n' "$origin" "$issuer" "$client" | scrub | tee "$out/config.txt"

# 1. /health: 200 + {"ok":true}. Tailscale issues the cert on first use, so retry.
code=000
for _ in $(seq 1 60); do
  code=$(curl -sS -o "$out/health.json" -w '%{http_code}' --max-time 15 "$origin/health" || true)
  [[ "$code" == 200 ]] && break
  sleep 5
done
if [[ "$code" == 200 ]] && [[ $(json "$out/health.json" 'd.get("ok") is True') == True ]]; then
  record health PASS "HTTP 200"
else
  record health FAIL "HTTP $code"
fi

# 2. /.well-known/t3-relay names this Pocket ID and client.
code=$(curl -sS -o "$out/well-known.json" -w '%{http_code}' --max-time 15 "$origin/.well-known/t3-relay" || true)
if [[ "$code" == 200 ]] && [[ $(json "$out/well-known.json" "d['oidc']['issuer'] == '$issuer' and d['oidc']['clientId'] == '$client'") == True ]]; then
  record well-known PASS "issuer and clientId match"
else
  record well-known FAIL "HTTP $code"
fi

# 3. Pocket ID discovery: exact issuer, device flow offered (headless CLI needs it).
code=$(curl -sS -o "$out/oidc-discovery.json" -w '%{http_code}' --max-time 15 "$issuer/.well-known/openid-configuration" || true)
if [[ "$code" == 200 ]] && [[ $(json "$out/oidc-discovery.json" "d['issuer'] == '$issuer' and d.get('device_authorization_endpoint','').startswith('https://') and d['token_endpoint'].startswith('https://')") == True ]]; then
  record oidc-discovery PASS "issuer exact, device flow present"
  device_ep=$(json "$out/oidc-discovery.json" "d['device_authorization_endpoint']")
  token_ep=$(json "$out/oidc-discovery.json" "d['token_endpoint']")
else
  record oidc-discovery FAIL "HTTP $code"
  device_ep="" token_ep=""
fi

# Relay token exchange with a junk DPoP proof. The relay checks resource and
# scope, then the subject token, then the proof, so reason=invalid_bearer means
# "token refused" and reason=invalid_dpop means "token accepted".
exchange() { # subject_token_file out_file
  curl -sS -o "$2" -w '%{http_code}' --max-time 15 -X POST "$origin/v1/client/dpop-token" \
    -H 'dpop: not-a-proof' \
    --data-urlencode grant_type=urn:ietf:params:oauth:grant-type:token-exchange \
    --data-urlencode "subject_token@$1" \
    --data-urlencode subject_token_type=urn:ietf:params:oauth:token-type:jwt \
    --data-urlencode requested_token_type=urn:ietf:params:oauth:token-type:access_token \
    --data-urlencode "resource=${origin%/}" \
    --data-urlencode scope=environment:status \
    --data-urlencode client_id=t3-web || true
}

# 4. A junk token is refused as a token.
printf 'not.a.jwt' >"$work/junk"
code=$(exchange "$work/junk" "$out/relay-junk-token.json")
if [[ "$code" == 401 ]] && [[ $(json "$out/relay-junk-token.json" "d.get('reason')") == invalid_bearer ]]; then
  record relay-rejects-junk PASS "401 invalid_bearer"
else
  record relay-rejects-junk FAIL "HTTP $code"
fi

# 5. Test user with a Pocket ID session: the static API key (k3d only) finds or
# creates $email, adds it to t3-relay-users, and mints an admin one-time access
# token that is exchanged into a session cookie. The key stays in this process.
api_key=$(kubectl -n pocket-id get secret pocket-id-static-api -o jsonpath='{.data.STATIC_API_KEY}' | base64 -d)
api() { curl -sS --max-time 15 -H "X-API-Key: $api_key" -H 'Content-Type: application/json' "$@"; }
find_uid() {
  api -G "$issuer/api/users" --data-urlencode "search=$email" |
    python3 -c "import json,sys; e=sys.argv[1].lower(); print(next((u['id'] for u in json.load(sys.stdin)['data'] if (u.get('email') or '').lower()==e), ''))" "$email" || true
}
uid=$(find_uid)
if [[ -z "$uid" ]]; then
  uid=$(api -X POST "$issuer/api/users" -d "$(python3 -c 'import json,sys; e=sys.argv[1]; print(json.dumps({"username":e.split("@")[0],"email":e,"emailVerified":True,"firstName":"T3","lastName":"Smoke"}))' "$email")" |
    python3 -c 'import json,sys; print(json.load(sys.stdin).get("id",""))' || true)
  created_uid=$uid
  if [[ -n "$uid" ]]; then echo "smoke user $email created"; else echo "smoke user $email: create failed"; fi
fi
gid=$(api -G "$issuer/api/user-groups" --data-urlencode search=t3-relay-users |
  python3 -c "import json,sys; print(next((g['id'] for g in json.load(sys.stdin)['data'] if g['name']=='t3-relay-users'), ''))" || true)
session=no
if [[ -n "$uid" && -n "$gid" ]]; then
  # Dedicated k3d group (ADR-038): setting its member list touches nothing else.
  api -o /dev/null -X PUT "$issuer/api/user-groups/$gid/users" -d "{\"userIds\":[\"$uid\"]}" || true
  ota=$(api -X POST "$issuer/api/users/$uid/one-time-access-token" -d '{"ttl":"5m"}' | python3 -c 'import json,sys; print(json.load(sys.stdin)["token"])' || true)
  code=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 15 -c "$jar" -X POST "$issuer/api/one-time-access-token/${ota:-none}" || true)
  unset ota
  [[ "$code" == 200 ]] && session=yes
fi
if [[ "$session" == yes ]]; then
  record pocket-id-user PASS "$email in t3-relay-users"
else
  record pocket-id-user FAIL "user=${uid:+found} group=${gid:+found}"
fi

approve() { # user_code -> HTTP status of the approval
  curl -sS -o /dev/null -w '%{http_code}' --max-time 15 -b "$jar" -X POST -G "$issuer/api/oidc/device/verify" --data-urlencode "code=$1" || true
}

# 6. Device flow with PKCE, like `t3 connect login --headless`: ID token for client.
id_token_ok=no
if [[ "$session" == yes && -n "$device_ep" ]]; then
  read -r verifier challenge < <(python3 -c '
import base64,hashlib,secrets
v=secrets.token_urlsafe(48)
c=base64.urlsafe_b64encode(hashlib.sha256(v.encode()).digest()).rstrip(b"=").decode()
print(v,c)')
  curl -sS --max-time 15 -o "$work/device.json" -X POST "$device_ep" \
    --data-urlencode "client_id=$client" --data-urlencode 'scope=openid profile email offline_access' \
    --data-urlencode "code_challenge=$challenge" --data-urlencode code_challenge_method=S256 || true
  device_code=$(json "$work/device.json" "d.get('device_code','')" || true)
  user_code=$(json "$work/device.json" "d.get('user_code','')" || true)
  code=$(approve "$user_code")
  if [[ -n "$device_code" && "$code" == 204 ]]; then
    curl -sS --max-time 15 -o "$work/token.json" -X POST "$token_ep" \
      --data-urlencode grant_type=urn:ietf:params:oauth:grant-type:device_code \
      --data-urlencode "device_code=$device_code" --data-urlencode "client_id=$client" \
      --data-urlencode "code_verifier=$verifier" || true
    { json "$work/token.json" "d.get('id_token','')" || true; } | tr -d '\n' >"$work/id_token"
    if [[ -s "$work/id_token" ]] && python3 - "$work/id_token" "$issuer" "$client" >"$out/id-token-claims.json" <<'PY'
import base64,json,sys
tok=open(sys.argv[1]).read().strip()
p=tok.split(".")[1]; c=json.loads(base64.urlsafe_b64decode(p+"="*(-len(p)%4)))
aud=c["aud"] if isinstance(c["aud"],list) else [c["aud"]]
print(json.dumps({"iss":c["iss"],"aud":aud}))
sys.exit(0 if c["iss"]==sys.argv[2] and sys.argv[3] in aud else 1)
PY
    then id_token_ok=yes; fi
  fi
  unset verifier device_code user_code
fi
if [[ "$id_token_ok" == yes ]]; then
  record oidc-device-flow PASS "ID token iss/aud match"
else
  record oidc-device-flow FAIL "approval HTTP ${code:-none}"
fi

# 7. The relay accepts that ID token (fails only at the junk proof).
if [[ "$id_token_ok" == yes ]]; then
  code=$(exchange "$work/id_token" "$out/relay-id-token.json")
  reason=$(json "$out/relay-id-token.json" "d.get('reason')" 2>/dev/null || true)
  if [[ "$code" == 401 && "$reason" == invalid_dpop ]]; then
    record relay-accepts-id-token PASS "401 invalid_dpop (token verified)"
  else
    record relay-accepts-id-token FAIL "HTTP $code reason=$reason"
  fi
else
  record relay-accepts-id-token FAIL "no ID token"
fi

# 8. Optional: the branch-built CLI signs in headless against this relay.
if [[ -z "${T3_CLI_IMAGE:-}" ]]; then
  record cli-headless-login SKIP "no CLI image (build: just t3-relay-cli-image)"
elif [[ "$session" != yes ]]; then
  record cli-headless-login SKIP "no Pocket ID user session"
else
  log="$work/cli.log"
  docker run --rm --network host -e HOME=/tmp \
    -e T3CODE_RELAY_URL="$origin" -e T3CODE_OIDC_ISSUER="$issuer" -e T3CODE_OIDC_CLIENT_ID="$client" \
    "$T3_CLI_IMAGE" connect login --headless >"$log" 2>&1 &
  cli=$!
  user_code=""
  for _ in $(seq 1 60); do
    user_code=$(sed -n 's/^Code: //p' "$log" | head -n1)
    [[ -n "$user_code" ]] && break
    kill -0 "$cli" 2>/dev/null || break
    sleep 2
  done
  [[ -n "$user_code" ]] && approve "$user_code" >/dev/null
  cli_rc=0
  wait "$cli" || cli_rc=$?
  # Keep the log as evidence without the code or the verification URL.
  sed -E 's/^Code: .*/Code: [redacted]/; s#https?://[^ ]*#[url redacted]#g' "$log" >"$out/cli-login.log"
  if [[ "$cli_rc" == 0 ]] && grep -q 'Signed in' "$log"; then
    record cli-headless-login PASS "t3 connect login --headless"
  else
    record cli-headless-login FAIL "exit $cli_rc"
  fi
  unset user_code
fi

printf '%s\n' "${results[@]}" >"$out/results.txt"
if [[ -n "$tailnet" ]]; then
  grep -rlF --exclude='*.png' "$tailnet" "$out" | xargs -r sed -i "s/$tailnet/<tailnet>/g" || true
fi
echo "failed checks: $fails"
[[ "$fails" == 0 ]]
