#!/usr/bin/env bash
# Tests the initPreScript in argocd/apps/forgejo/values.yaml: it must turn the one
# DATABASE_URL into the ini fragment Forgejo's [database] section needs (ADR-043 OQ5),
# decode the credentials exactly, fail loudly on anything that is not a postgres URI,
# and never print a secret.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
values="$root/argocd/apps/forgejo/values.yaml"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failed=0
ok()   { echo "ok: $1"; }
fail() { echo "FAIL: $1"; failed=1; }

yq -r '.initPreScript' "$values" > "$work/script.sh"
[[ -s $work/script.sh && $(cat "$work/script.sh") != null ]] || { echo "FAIL: initPreScript missing in $values"; exit 1; }

# run <name> <DATABASE_URL>: sets $dir (fragment dir), $out (stdout+stderr), $rc
run() {
  dir="$work/$1"; mkdir -p "$dir"
  set +e
  out=$(DATABASE_URL="$2" FORGEJO_DB_INI_DIR="$dir" bash -c 'set -euo pipefail; source "$1"' _ "$work/script.sh" 2>&1)
  rc=$?
  set -e
}
frag() { cat "$dir/.d/database"; }   # the real file behind the symlink

expect_frag() { # <case> <expected line>...
  local c=$1; shift; local line
  for line in "$@"; do
    frag | grep -qxF -- "$line" || { fail "$c: fragment lacks '${line%%=*}=…'"; return; }
  done
  ok "$c"
}

run plain 'postgresql://forgejo:s3cret@postgresql-rw.postgresql.svc.cluster.local:5432/forgejo'
[[ $rc -eq 0 ]] || fail "plain: rc=$rc"
expect_frag plain 'HOST = postgresql-rw.postgresql.svc.cluster.local:5432' 'NAME = forgejo' 'USER = forgejo' 'PASSWD = s3cret' 'SSL_MODE = disable'
[[ -L $dir/database && $(readlink "$dir/database") == .d/database ]] && ok "plain: symlink database -> .d/database" || fail "plain: symlink"
[[ $out != *s3cret* ]] && ok "plain: no password in output" || fail "plain: password printed"
[[ $(stat -c %a "$dir/.d/database") == 600 ]] && ok "plain: fragment mode 600" || fail "plain: fragment mode"

run noport 'postgres://u:p@h/db?sslmode=require'
[[ $rc -eq 0 ]] || fail "noport: rc=$rc"
expect_frag noport 'HOST = h:5432' 'NAME = db' 'USER = u' 'PASSWD = p' 'SSL_MODE = require'

run params 'postgresql://u:p@h:5432/db?application_name=forgejo&sslmode=verify-full'
expect_frag params 'NAME = db' 'SSL_MODE = verify-full'

run encoded 'postgresql://u:p%40ss%3Aw%2Fd%25@h:6543/db'
[[ $rc -eq 0 ]] || fail "encoded: rc=$rc"
expect_frag encoded 'PASSWD = p@ss:w/d%' 'HOST = h:6543'
[[ $out != *'p@ss'* ]] && ok "encoded: no password in output" || fail "encoded: password printed"

run backslash 'postgresql://u:a%5Cnb@h/db'
expect_frag backslash 'PASSWD = a\nb'

for bad in 'mysql://u:p@h/db' 'postgresql://h/db' 'postgresql://u:p@h' ''; do
  run "bad-${bad//[^a-z]/_}" "$bad"
  if [[ $rc -ne 0 && ! -e $dir/database && ! -e $dir/.d/database ]]; then ok "rejects '${bad:-empty}'"; else fail "rejects '${bad:-empty}' (rc=$rc)"; fi
done

exit $failed
