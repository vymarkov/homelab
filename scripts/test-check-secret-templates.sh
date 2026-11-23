#!/usr/bin/env bash
# Fixture tests for scripts/check-secret-templates.sh.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
guard="$root/scripts/check-secret-templates.sh"
failed=0

# run_case <name> <expected-exit> <relative-path> <content>
run_case() {
  local name=$1 want=$2 rel=$3 content=$4 tmp got
  tmp=$(mktemp -d)
  mkdir -p "$tmp/$(dirname "$rel")"
  printf '%s\n' "$content" >"$tmp/$rel"
  got=0
  bash "$guard" "$tmp" >/dev/null 2>&1 || got=$?
  rm -rf "$tmp"
  if [[ $got -eq $want ]]; then
    echo "ok: $name"
  else
    echo "FAIL: $name (want exit $want, got $got)"
    failed=1
  fi
}

tpl() { # tpl <stringData lines, already indented 12 spaces>
  printf 'apiVersion: isindir.github.com/v1alpha3\nkind: SopsSecret\nmetadata:\n  name: x\n  namespace: x\nspec:\n  secretTemplates:\n    - name: x\n      stringData:\n%s\n' "$1"
}
path=argocd/x/sopssecret-x.yaml.example

run_case valid_all_kinds 0 "$path" "$(tpl $'        a: \'{{ template "password" "db" }}\'\n        b: \'{{ template "secret" "tok" }}\'\n        c: \'{{ template "user" "SMTP_PASSWORD" }}\'\n        d: \'{{ template "hexsecret" "k" }}\'\n        e: \'postgresql://u:{{ template "password" "db" }}@h:5432/d?sslmode=require\'')"
run_case empty_value_allowed 0 "$path" "$(tpl '        a: ""')"
run_case username_literal_allowed 0 "$path" "$(tpl '        username: app')"
run_case unknown_helper 1 "$path" "$(tpl $'        a: \'{{ template "foo" "x" }}\'')"
run_case template_syntax_error 1 "$path" "$(tpl $'        a: \'{{ template "password" \'')"
run_case literal_changeme 1 "$path" "$(tpl '        a: changeme')"
run_case literal_plain_value 1 "$path" "$(tpl '        a: hunter2')"
run_case not_a_sopssecret 1 "$path" $'apiVersion: v1\nkind: Secret\nmetadata:\n  name: x'
run_case unparseable_yaml 1 "$path" 'a: [unclosed'
run_case stray_example_yaml 1 argocd/x/foo.example.yaml "$(tpl '        a: ""')"
run_case no_templates_at_all 0 argocd/x/readme.txt 'nothing'

exit "$failed"
