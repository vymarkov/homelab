#!/usr/bin/env bash
# ADR-038 smoke for the k3d T3 Connect relay. Run on a tailnet host with
# KUBECONFIG pointing at the k3d cluster (eval "$(just k3d-env)").
# Never prints tokens, codes, cookies or keys. Exit 0 only if every required
# check passes. Evidence (public values only) goes to $EVIDENCE_DIR.
# Never reads or writes repo-root .env (worker auth-key line is read-only).
#
# Env: T3_TEST_EMAIL (default t3-smoke@example.com; created for the run and
#        deleted at exit if it did not exist; an existing user is kept)
#      EVIDENCE_DIR (default artifacts/t3-relay)
#      T3_CLI_IMAGE (optional: fork CLI image; unset skips cli-headless-login)
#      T3_E2E (auto|1|0, default auto), T3_E2E_SERVE_PORT (Tailscale Serve
#        HTTPS port, default 10443), T3_E2E_LOCAL_PORT (default 38773),
#        TS_SOCKET (default /var/run/tailscale/tailscaled.sock): check 9
set -euo pipefail

email="${T3_TEST_EMAIL:-t3-smoke@example.com}"
out="${EVIDENCE_DIR:-artifacts/t3-relay}"
mkdir -p "$out"
work=$(mktemp -d)
chmod 700 "$work"
created_uid=""
egress_created=""
cleanup() {
  if [[ -n "${e2e_container:-}" ]]; then
    # t3 removes its own Serve route on shutdown; a route still pointing at our
    # server after that (hard kill) is removed. Other routes are never touched.
    docker stop -t 30 "$e2e_container" >/dev/null 2>&1 || true
    docker rm -f "$e2e_container" >/dev/null 2>&1 || true
    if tailscale serve status --json 2>/dev/null | python3 -c '
import json,sys
d=json.load(sys.stdin); port,local=sys.argv[1],sys.argv[2]
ours=any(h.get("Proxy","").endswith(":"+local) for k,v in (d.get("Web") or {}).items() if k.endswith(":"+port) for h in (v.get("Handlers") or {}).values())
sys.exit(0 if ours else 1)' "$e2e_port" "$e2e_local"; then
      tailscale serve --https="$e2e_port" off >/dev/null 2>&1 || true
      echo "removed the leftover Tailscale Serve route on port $e2e_port"
    fi
    echo "e2e host stopped"
  fi
  if [[ -n "$created_uid" ]]; then
    code=$(api -o /dev/null -w '%{http_code}' -X DELETE "$issuer/api/users/$created_uid" || true)
    echo "smoke user $email deleted: HTTP $code"
  fi
  if [[ -n "$egress_created" ]]; then
    # Only the Service this run created; the operator removes its proxy device.
    kubectl -n t3-relay delete service t3-relay-egress --ignore-not-found --wait=false >/dev/null 2>&1 || true
    echo "egress Service t3-relay-egress removed"
  fi
  rm -rf "$work"
}
trap cleanup EXIT
jar="$work/cookies"
fails=0
results=()

record() { # name status detail
  printf '%-28s %s %s\n' "$1" "$2" "${3:-}" | scrub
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

# Device flow with PKCE, like `t3 connect login --headless`, approved with the
# test user's session. Writes the ID token to $1 (in $work, never printed).
device_id_token() { # token_file -> 0 when iss/aud match
  local verifier challenge device_code user_code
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
  [[ -n "$device_code" && "$code" == 204 ]] || return 1
  curl -sS --max-time 15 -o "$work/token.json" -X POST "$token_ep" \
    --data-urlencode grant_type=urn:ietf:params:oauth:grant-type:device_code \
    --data-urlencode "device_code=$device_code" --data-urlencode "client_id=$client" \
    --data-urlencode "code_verifier=$verifier" || true
  { json "$work/token.json" "d.get('id_token','')" || true; } | tr -d '\n' >"$1"
  rm -f "$work/token.json"
  [[ -s "$1" ]] && python3 - "$1" "$issuer" "$client" >"$out/id-token-claims.json" <<'PY'
import base64,json,sys
tok=open(sys.argv[1]).read().strip()
p=tok.split(".")[1]; c=json.loads(base64.urlsafe_b64decode(p+"="*(-len(p)%4)))
aud=c["aud"] if isinstance(c["aud"],list) else [c["aud"]]
print(json.dumps({"iss":c["iss"],"aud":aud}))
sys.exit(0 if c["iss"]==sys.argv[2] and sys.argv[3] in aud else 1)
PY
}

# Runs the CLI image with args, approves the device code it prints, and keeps
# the log as $out/$1 without the code or any URL. Returns the CLI exit code.
cli_with_code() { # evidence_name docker-run-args...
  local name=$1 log="$work/cli.log" pid user_code="" rc=0
  shift
  docker run --rm "$@" >"$log" 2>&1 &
  pid=$!
  for _ in $(seq 1 60); do
    user_code=$(sed -n 's/^Code: //p' "$log" | head -n1)
    [[ -n "$user_code" ]] && break
    kill -0 "$pid" 2>/dev/null || break
    sleep 2
  done
  [[ -n "$user_code" ]] && approve "$user_code" >/dev/null
  wait "$pid" || rc=$?
  sed -E 's/^Code: .*/Code: [redacted]/; s#https?://[^ ]*#[url redacted]#g' "$log" >"$out/$name"
  return "$rc"
}

# 6. Device flow with PKCE: ID token for client.
id_token_ok=no
if [[ "$session" == yes && -n "$device_ep" ]] && device_id_token "$work/id_token"; then
  id_token_ok=yes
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
cli_env=(-e T3CODE_RELAY_URL="$origin" -e T3CODE_OIDC_ISSUER="$issuer" -e T3CODE_OIDC_CLIENT_ID="$client")
if [[ -z "${T3_CLI_IMAGE:-}" ]]; then
  record cli-headless-login SKIP "no CLI image (set T3_CLI_IMAGE)"
elif [[ "$session" != yes ]]; then
  record cli-headless-login SKIP "no Pocket ID user session"
else
  cli_rc=0
  cli_with_code cli-login.log --network host -e HOME=/tmp "${cli_env[@]}" "$T3_CLI_IMAGE" connect login --headless || cli_rc=$?
  if [[ "$cli_rc" == 0 ]] && grep -q 'Signed in' "$work/cli.log"; then
    record cli-headless-login PASS "t3 connect login --headless"
  else
    record cli-headless-login FAIL "exit $cli_rc"
  fi
fi

# 9. End to end: a host on this machine links publish-only and serves itself
# through Tailscale Serve on the machine's own tailscaled (no new device); a
# second client on the same account lists it via the relay, connects and
# opens a project. T3_E2E=auto (default) skips when a prerequisite is missing,
# T3_E2E=1 fails instead, T3_E2E=0 skips.
e2e_mode="${T3_E2E:-auto}"
e2e_port="${T3_E2E_SERVE_PORT:-10443}"
e2e_local="${T3_E2E_LOCAL_PORT:-38773}"
ts_sock="${TS_SOCKET:-/var/run/tailscale/tailscaled.sock}"
e2e_why=""
if [[ "$e2e_mode" == 0 ]]; then e2e_why="T3_E2E=0"
elif [[ -z "${T3_CLI_IMAGE:-}" ]]; then e2e_why="no CLI image"
elif [[ "$id_token_ok" != yes ]]; then e2e_why="no signed-in test user"
elif ! command -v tailscale >/dev/null; then e2e_why="no tailscale CLI on this machine"
elif [[ ! -S "$ts_sock" ]]; then e2e_why="no tailscaled socket at $ts_sock (set TS_SOCKET)"
elif ! tailscale serve status --json >"$work/serve-before.json" 2>/dev/null; then
  e2e_why="tailscale serve status failed (needs: sudo tailscale set --operator=node after tailscale up)"
elif [[ $(json "$work/serve-before.json" "str(any(k.endswith(':$e2e_port') for k in (d.get('Web') or {})) or '$e2e_port' in (d.get('TCP') or {}))") == True ]]; then
  e2e_why="Tailscale Serve port $e2e_port is already in use (set T3_E2E_SERVE_PORT)"
fi
if [[ -n "$e2e_why" ]]; then
  status=SKIP; [[ "$e2e_mode" == 1 && "$e2e_why" != "T3_E2E=0" ]] && status=FAIL
  for n in env-published env-visible-to-second-client env-connect; do record "$n" "$status" "$e2e_why"; done
else
  ts_host=$(tailscale status --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["Self"]["DNSName"].rstrip("."))')
  public_url="https://${ts_host}:${e2e_port}/"
  # The relay pod cannot reach Serve on this machine directly: tailscaled hands
  # Serve only WireGuard traffic, and the pod cannot resolve this name. Route it
  # through an operator egress proxy. The target is this machine's own name read
  # above, so nothing host-specific is committed. Needs the DNSConfig and the
  # coredns-custom ts.net stub that Terraform adds while the relay is on. An
  # existing Service is left alone (and not removed at exit).
  if ! kubectl -n t3-relay get service t3-relay-egress >/dev/null 2>&1; then
    if kubectl apply -f - >/dev/null <<EOF
apiVersion: v1
kind: Service
metadata:
  name: t3-relay-egress
  namespace: t3-relay
  annotations:
    tailscale.com/tailnet-fqdn: ${ts_host}
spec:
  type: ExternalName
  externalName: placeholder
  ports:
    - {name: https, port: 443, protocol: TCP}
    - {name: serve, port: 10443, protocol: TCP}
EOF
    then egress_created=yes; echo "egress Service t3-relay-egress created for this machine"
    else echo "could not create the egress Service t3-relay-egress"; fi
  fi
  sock_dir=$(dirname "$(readlink -f "$ts_sock")")
  e2e_home="$work/t3home"
  mkdir -p "$e2e_home"
  host_args=(--network host --user "$(id -u):$(id -g)" -e HOME=/t3home -v "$e2e_home:/t3home"
    -v "$(readlink -f "$(command -v tailscale)"):/usr/local/bin/tailscale:ro" -v "$sock_dir:/var/run/tailscale"
    "${cli_env[@]}")
  e2e_container="t3-relay-e2e-$$"
  published=no env_id=""
  # (a) link publish-only (signs in with a device code), then serve in the background.
  if cli_with_code e2e-link.log "${host_args[@]}" "$T3_CLI_IMAGE" connect link --publish-only --headless &&
    docker run -d --name "$e2e_container" "${host_args[@]}" -e T3CODE_PUBLIC_URL="$public_url" \
      "$T3_CLI_IMAGE" serve --tailscale-serve --tailscale-serve-port "$e2e_port" --port "$e2e_local" >/dev/null; then
    for _ in $(seq 1 36); do
      env_id=$(curl -sS --max-time 10 "${public_url}.well-known/t3/environment" 2>/dev/null |
        python3 -c 'import json,sys; print(json.load(sys.stdin)["environmentId"])' 2>/dev/null || true)
      [[ -n "$env_id" ]] && break
      sleep 5
    done
    for _ in $(seq 1 24); do
      docker run --rm "${host_args[@]}" "$T3_CLI_IMAGE" connect status --json 2>/dev/null >"$work/status.json" || true
      [[ $(json "$work/status.json" "d.get('linked') is True and d.get('linkMode') == 'publish_only'" 2>/dev/null) == True ]] && published=yes && break
      sleep 5
    done
  fi
  json "$work/status.json" "__import__('json').dumps({k: d.get(k) for k in ('desired','authenticated','linked','linkMode','revoked')})" >"$out/e2e-host-status.json" 2>/dev/null || true
  if docker inspect "$e2e_container" >/dev/null 2>&1; then
    docker logs "$e2e_container" 2>&1 | grep -iE 'tailscale serve|t3 connect|linked|publish|error|fail|ffi' |
      grep -viE 'token|pair|secret|code:|#' | sed -E 's#https?://[^ "]*#[url redacted]#g' >"$out/e2e-host.log" || true
  fi
  if [[ "$published" == yes && -n "$env_id" ]]; then
    record env-published PASS "linked publish-only, served at its tailnet URL"
  else
    served=yes; [[ -n "$env_id" ]] || served="no (Tailscale Serve: operator permission? see e2e-host.log)"
    record env-published FAIL "linked=$published served=$served"
  fi
  # The relay calls the host to mint the connect credential, so the pod must reach it.
  # A new egress proxy needs ~1 min before its DNS record reaches the nameserver.
  reach=""
  for _ in $(seq 1 30); do
    reach=$(kubectl -n t3-relay exec deploy/app-t3-relay -- node -e \
      'fetch(process.argv[1]+".well-known/t3/environment",{signal:AbortSignal.timeout(10000)}).then(r=>console.log(r.status)).catch(e=>console.log(e.cause?.code||e.name))' \
      "$public_url" 2>/dev/null || echo exec-failed)
    [[ "$reach" == 200 ]] && break
    sleep 10
  done
  echo "relay pod -> host URL: $reach" | tee "$out/e2e-relay-reach.txt"
  # (b) second client: a fresh sign-in on the same account, then list, connect, open.
  if [[ "$published" == yes ]] && device_id_token "$work/id_token2"; then
    docker run --rm --network host --user "$(id -u):$(id -g)" --entrypoint node \
      -v "$work/id_token2:/run/id_token:ro" -v "$(cd "$(dirname "$0")" && pwd)/e2e-client.mjs:/e2e-client.mjs:ro" \
      -v "$(cd "$out" && pwd):/out" -e ID_TOKEN_FILE=/run/id_token -e OUT_DIR=/out \
      -e RELAY_URL="$origin" -e ENV_ID="$env_id" -e PUBLIC_URL="$public_url" -e PROJECT_ROOT=/t3home/e2e-project \
      "$T3_CLI_IMAGE" /e2e-client.mjs >"$work/client.txt" 2>&1 || true
    docker logs "$e2e_container" 2>&1 | grep -iE 'tailscale serve|t3 connect|linked|publish' |
      grep -viE 'token|pair|secret|code:|#' | sed -E 's#https?://[^ "]*#[url redacted]#g' >"$out/e2e-host.log" || true
    for n in env-visible-to-second-client env-connect; do
      line=$(grep -m1 "^$n " "$work/client.txt" || true)
      if [[ -n "$line" ]]; then
        read -r _ st detail <<<"$line"
        record "$n" "$st" "$detail"
      else
        record "$n" FAIL "client: $(tail -n1 "$work/client.txt" | cut -c1-120)"
      fi
    done
  else
    record env-visible-to-second-client FAIL "no published environment or second sign-in failed"
    record env-connect FAIL "not attempted"
  fi
fi

e2e_status=PASS
for n in env-published env-visible-to-second-client env-connect; do
  case " ${results[*]} " in
    *" $n=PASS "*) ;;
    *" $n=SKIP "*) [[ "$e2e_status" == PASS ]] && e2e_status=SKIP ;;
    *) e2e_status=FAIL ;;
  esac
done
record e2e-environment "$e2e_status" "publish-only host -> relay -> second client"

printf '%s\n' "${results[@]}" >"$out/results.txt"
if [[ -n "$tailnet" ]]; then
  grep -rlF --exclude='*.png' "$tailnet" "$out" | xargs -r sed -i "s/$tailnet/<tailnet>/g" || true
fi
echo "failed checks: $fails"
[[ "$fails" == 0 ]]
