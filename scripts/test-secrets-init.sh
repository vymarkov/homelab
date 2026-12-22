#!/usr/bin/env bash
# Tests for scripts/secrets-init.sh. Works on a temp copy of the templates with a
# throwaway age key; never touches the real tree.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
init="$root/scripts/secrets-init.sh"
failed=0
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

ok()   { echo "ok: $1"; }
fail() { echo "FAIL: $1"; failed=1; }

age-keygen -o "$work/key.txt" 2>/dev/null
pub=$(age-keygen -y "$work/key.txt")
export SOPS_AGE_KEY_FILE="$work/key.txt"

fresh_tree() { # fresh_tree <dir>
  mkdir -p "$1"
  (cd "$root" && find argocd -name '*.yaml.example' -print0 | xargs -0 -I{} cp --parents {} "$1")
}
dec() { sops -d "$1"; }                       # decrypt a generated file
val() { dec "$1" | yq -r "$2"; }              # val <file> <yq path>
enc_count() { find "$1/argocd" -name '*.enc.yaml' | wc -l; }

t=$work/a; fresh_tree "$t"
out=$(cd "$t" && AGE_RECIPIENT=$pub bash "$init" "$t" 2>&1)

# (a) all 21 created and decryptable with the throwaway key
n=$(enc_count "$t"); good=0
while IFS= read -r f; do dec "$f" >/dev/null 2>&1 && good=$((good+1)); done < <(find "$t/argocd" -name '*.enc.yaml')
[[ $n -eq 21 && $good -eq 21 ]] && ok "creates_and_decrypts_21" || fail "creates_and_decrypts_21 (n=$n good=$good)"
grep -q 'created 21, skipped 0' <<<"$out" && ok "reports_counts" || fail "reports_counts"

# (c) role password equals the password inside the URI
role=$(val "$t/argocd/pocket-id/sopssecret-postgresql-pocketid-role.enc.yaml" '.spec.secretTemplates[0].stringData.password')
uri=$(val "$t/argocd/apps/pocket-id/secrets/sopssecret-pocket-id-db.enc.yaml" '.spec.secretTemplates[0].stringData.DB_CONNECTION_STRING')
[[ $uri == "postgresql://pocketid:${role}@postgresql-rw.postgresql.svc.cluster.local:5432/pocketid" ]] && ok "role_password_matches_uri" || fail "role_password_matches_uri"

# Backstage ships both keys, same password
bs=$t/argocd/apps/backstage/secrets/sopssecret-backstage.enc.yaml
bpw=$(val "$bs" '.spec.secretTemplates[0].stringData.POSTGRES_PASSWORD')
[[ $(val "$bs" '.spec.secretTemplates[0].stringData.POSTGRES_URL') == "postgresql://backstage:${bpw}@postgresql-rw.postgresql.svc.cluster.local:5432" ]] && ok "backstage_both_keys_same_password" || fail "backstage_both_keys_same_password"

# LiteLLM: role password equals the password inside DATABASE_URL
lrole=$(val "$t/argocd/litellm/sopssecret-postgresql-litellm-role.enc.yaml" '.spec.secretTemplates[0].stringData.password')
luri=$(val "$t/argocd/apps/litellm/secrets/sopssecret-litellm.enc.yaml" '.spec.secretTemplates[0].stringData.DATABASE_URL')
[[ $luri == "postgresql://litellm:${lrole}@postgresql-rw.postgresql.svc:5432/litellm" ]] && ok "litellm_role_password_matches_uri" || fail "litellm_role_password_matches_uri"

# generated value formats: password 48 hex, hexsecret 64 hex, secret base64 of 32 bytes
[[ $role =~ ^[0-9a-f]{48}$ ]] && ok "password_is_48_hex" || fail "password_is_48_hex"
ots=$t/argocd/apps/onetimesecret/secrets/sopssecret-onetimesecret.enc.yaml
[[ $(val "$ots" '.spec.secretTemplates[0].stringData.SECRET') =~ ^[0-9a-f]{64}$ ]] && ok "hexsecret_is_64_hex" || fail "hexsecret_is_64_hex"
[[ $(val "$bs" '.spec.secretTemplates[0].stringData.AUTH_SESSION_SECRET' | base64 -d | wc -c) -eq 32 ]] && ok "secret_is_32_bytes_base64" || fail "secret_is_32_bytes_base64"
# same id in two files of one run, different ids differ
[[ $(val "$ots" '.spec.secretTemplates[0].stringData.AUTH_DATABASE_URL') == *"$(val "$t/argocd/onetimesecret/sopssecret-postgresql-onetimesecret-role.enc.yaml" '.spec.secretTemplates[0].stringData.password')"* ]] && ok "shared_id_across_files" || fail "shared_id_across_files"
[[ $(val "$ots" '.spec.secretTemplates[0].stringData.SECRET') != $(val "$ots" '.spec.secretTemplates[0].stringData.AUTH_SECRET') ]] && ok "different_ids_differ" || fail "different_ids_differ"

# (h) SMTP_PASSWORD unset -> empty string
[[ -z $(val "$t/argocd/apps/onetimesecret/secrets/sopssecret-onetimesecret.enc.yaml" '.spec.secretTemplates[0].stringData.SMTP_PASSWORD') ]] && ok "optional_user_value_empty" || fail "optional_user_value_empty"

# (f) nothing secret on stdout/stderr
leak=0
while IFS= read -r f; do
  while IFS= read -r v; do [[ ${#v} -ge 20 ]] && grep -qF -- "$v" <<<"$out" && leak=1; done < <(dec "$f" | yq -r '.spec.secretTemplates[].stringData[] | select(. != null)' | grep -v '^$' | head -50)
done < <(find "$t/argocd" -name '*.enc.yaml')
[[ $leak -eq 0 ]] && ok "no_secret_on_output" || fail "no_secret_on_output"

# (b) second run changes nothing
sum1=$(cd "$t" && find argocd -name '*.enc.yaml' -print0 | sort -z | xargs -0 sha256sum)
out2=$(cd "$t" && AGE_RECIPIENT=$pub bash "$init" "$t" 2>&1)
sum2=$(cd "$t" && find argocd -name '*.enc.yaml' -print0 | sort -z | xargs -0 sha256sum)
[[ $sum1 == "$sum2" ]] && grep -q 'created 0, skipped 21' <<<"$out2" && ok "second_run_changes_nothing" || fail "second_run_changes_nothing"

# (d) override verbatim; special characters survive; role secret still created
t=$work/d; fresh_tree "$t"
special='postgresql://u:p@a&b$c%40"q'"'"'x@db.example.com:5432/d?x=1&y=2'
(cd "$t" && AGE_RECIPIENT=$pub ATUIN_DATABASE_URI="$special" SMTP_PASSWORD="a'b" bash "$init" "$t" >/dev/null 2>&1)
[[ $(val "$t/argocd/apps/atuin/secrets/sopssecret-atuin-db.enc.yaml" '.spec.secretTemplates[0].stringData.ATUIN_DB_URI') == "$special" ]] && ok "override_verbatim_special_chars" || fail "override_verbatim_special_chars"
[[ -f $t/argocd/atuin/sopssecret-postgresql-atuin-role.enc.yaml ]] && ok "override_keeps_role_secret" || fail "override_keeps_role_secret"
[[ $(val "$t/argocd/apps/onetimesecret/secrets/sopssecret-onetimesecret.enc.yaml" '.spec.secretTemplates[0].stringData.SMTP_PASSWORD') == "a'b" ]] && ok "user_value_with_quote" || fail "user_value_with_quote"
# OneTimeSecret migrations URI defaults to the main override
(cd "$work" && rm -rf o && true); t=$work/o; fresh_tree "$t"
(cd "$t" && AGE_RECIPIENT=$pub ONETIMESECRET_DATABASE_URI='postgres://x:y@h/db' bash "$init" "$t" >/dev/null 2>&1)
f=$t/argocd/apps/onetimesecret/secrets/sopssecret-onetimesecret.enc.yaml
[[ $(val "$f" '.spec.secretTemplates[0].stringData.AUTH_DATABASE_URL_MIGRATIONS') == 'postgres://x:y@h/db' ]] && ok "migrations_uri_defaults_to_main" || fail "migrations_uri_defaults_to_main"

# (e) no recipient and no keys file: clear error, nothing written
t=$work/e; fresh_tree "$t"; mkdir -p "$work/emptyhome"
got=0; (cd "$t" && env -u AGE_RECIPIENT HOME="$work/emptyhome" bash "$init" "$t" >/dev/null 2>"$work/e.err") || got=$?
[[ $got -ne 0 && $(enc_count "$t") -eq 0 && -s $work/e.err ]] && ok "no_recipient_fails_cleanly" || fail "no_recipient_fails_cleanly (exit $got)"

# recipient derived from ~/.config/sops/age/keys.txt
t=$work/h; fresh_tree "$t"; mkdir -p "$work/home/.config/sops/age"; cp "$work/key.txt" "$work/home/.config/sops/age/keys.txt"
(cd "$t" && env -u AGE_RECIPIENT HOME="$work/home" bash "$init" "$t" >/dev/null 2>&1)
[[ $(enc_count "$t") -eq 21 ]] && ok "recipient_from_keys_file" || fail "recipient_from_keys_file"

# (g) existing .sops.yaml with another recipient: warn, leave untouched, still encrypt to ours
t=$work/g; fresh_tree "$t"
other=$(age-keygen 2>/dev/null | grep -o 'age1[a-z0-9]*' | head -1)
printf 'creation_rules:\n  - path_regex: .*\n    age: %s\n' "$other" >"$t/.sops.yaml"; cp "$t/.sops.yaml" "$work/sops.before"
w=$(cd "$t" && AGE_RECIPIENT=$pub bash "$init" "$t" 2>&1 >/dev/null || true)
cmp -s "$t/.sops.yaml" "$work/sops.before" && grep -qi 'sops.yaml' <<<"$w" && [[ $(enc_count "$t") -eq 21 ]] && ok "existing_sops_yaml_warns_and_is_kept" || fail "existing_sops_yaml_warns_and_is_kept"

# .sops.yaml is created when absent
t=$work/s; fresh_tree "$t"; (cd "$t" && AGE_RECIPIENT=$pub bash "$init" "$t" >/dev/null 2>&1)
grep -q "$pub" "$t/.sops.yaml" && ok "creates_sops_yaml_when_absent" || fail "creates_sops_yaml_when_absent"

exit "$failed"
