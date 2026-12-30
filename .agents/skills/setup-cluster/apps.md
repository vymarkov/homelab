# Choosing the apps

Every cluster gets the core: Argo CD, the Tailscale operator, Pocket ID (SSO),
PostgreSQL (CNPG), Garage (in-cluster S3), Reloader, the SOPS operator and
Homepage. The apps below are optional. Each one is switched in two places that
must agree: its Terraform arguments in `examples/complete/main.tf` (inside
`module "k8s"`) and its Argo CD rows in `argocd/config/features.k3d.yaml`.

| App | Default | Terraform arguments | Argo CD rows | Needs from the human |
| --- | --- | --- | --- | --- |
| Vaultwarden | on | `vaultwarden_enabled` | `app-vaultwarden`, `app-vaultwarden-database` | nothing |
| Jellyfin | on | `jellyfin_enabled` | `app-jellyfin` | nothing (plays two generated clips; a real library needs an NFS export and an overlay file) |
| Plex | on | `plex_enabled` | `app-plex` | nothing to start; claiming it needs a plex.tv account |
| Forgejo | on | `forgejo_enabled` | `app-forgejo`, `app-forgejo-database` | nothing |
| LiteLLM | on | `litellm_enabled` | `app-litellm`, `app-litellm-database`, `app-playwright-mcp` | LLM provider keys and a Tailscale API key in Secret `litellm` (the pod is not Ready without the Tailscale key), an Argo CD read-only token for its MCP |
| OneTimeSecret | off | `onetimesecret_enabled` | `app-onetimesecret`, `app-onetimesecret-database` | nothing |
| Verdaccio | off | `verdaccio_enabled` | `app-verdaccio` | a real `verdaccio.htpasswd` line to log in |
| Hermes | off | `hermes_agent_enabled` | `enabled` in `argocd/apps/hermes-agent/roster/leader.yaml` | an OpenRouter API key and a Telegram bot token |
| Coder | off | `coder_enabled`, `coder_template_enabled` | `platform-coder`, `platform-coder-database` | a GitHub App (`coder_external_auth_enabled requires …`) |
| Backstage | off | `backstage_enabled` | `app-backstage`, `app-backstage-db-role` | a repo on GitHub and its token in `argocd.github_token` (`backstage_enabled requires argocd_github_token`) |

Each app adds one Tailscale certificate (Hermes two), from the same 50 a week
per tailnet that SKILL.md step 7 warns about.

## Ask (SKILL.md step 2)

Ask with your question tool, multi-select, the "on" rows pre-selected, and
say what each "Needs" cell asks of the human.

## Apply (SKILL.md step 4)

For **every** row, chosen or not, write the choice as a literal `true` or
`false` (Hermes: the string `"true"` or `"false"`):

1. **Terraform:** where `examples/complete/main.tf` sets the
   argument to a literal, change the literal (`set_literal`). Where it reads
   `var.X`, keep that and change the `default` of `variable "X"` in
   `examples/complete/variables.tf` (`set_default`): `just provision`
   overrides some of them per stage (`-var 'coder_enabled=false'` until
   Pocket ID is up), which a literal would defeat. Skip an argument whose
   value already matches. Never add a `variable` block (AGENTS.md).
2. **Argo CD:** set `enabled` on each row in `argocd/config/features.k3d.yaml`,
   adding the row if it is missing; Hermes is its roster file.

```bash
set_literal() {  # set_literal <argument> <true|false>, in examples/complete/main.tf
  sed -i -E "s/^(  $1 += )(true|false)\$/\1$2/" examples/complete/main.tf
}
set_default() {  # set_default <variable> <true|false>, only inside that variable block
  awk -v v="variable \"$1\" {" -v val="$2" '
    $0 == v {hit = 1}
    hit && /^  default *= *(true|false)$/ {sub(/(true|false)$/, val); hit = 0}
    /^}/ {hit = 0}
    {print}' examples/complete/variables.tf > /tmp/variables.tf.new &&
  mv /tmp/variables.tf.new examples/complete/variables.tf
}
set_literal vaultwarden_enabled true; set_default coder_enabled false   # … per row
f=argocd/config/features.k3d.yaml
set_row() {  # set_row <row> <true|false>; appends the row when it is missing
  N="$1" E="$2" mise exec -- yq -i '. += [{"name": strenv(N)}] | unique_by(.name) |
    (.[] | select(.name == strenv(N)) | .enabled) = strenv(E)' "$f"
}
set_row app-vaultwarden true   # … one line per row of the table
E=false   # "true" when Hermes was chosen
E="$E" mise exec -- yq -i '.enabled = strenv(E)' argocd/apps/hermes-agent/roster/leader.yaml
```

Check: `git diff -U0 examples/complete` changes only the arguments and
defaults of the table, nothing else (a wrong match can turn off Garage). For
every row the Terraform value and the Argo CD `enabled` value agree, and
`mise exec -- yq '.[] | select(.enabled == "true") | .name' "$f"` lists the
chosen rows and the core rows already there, and nothing you turned off.

**Turning an app off on a cluster that already runs it** (not a first run):
both ApplicationSets set `preserveResourcesOnDeletion`, so removing the
Application leaves its workloads and Tailscale Ingresses running. After
provision, list what is left for each app turned off:

```bash
KUBECONFIG=$PWD/kubeconfig mise exec -- kubectl get deploy,sts,ingress -A -o json \
  | A=app-onetimesecret mise exec -- yq -p json -r '.items[] | select((.metadata.annotations["argocd.argoproj.io/tracking-id"] // "") | test("^" + strenv(A) + ":")) | .kind + "/" + .metadata.name + " -n " + .metadata.namespace'
```

`A` is the Argo CD row (Hermes: `hermes-leader`). Show the list to the human
and delete it only after they agree.

## Hermes secrets (SKILL.md step 5)

Only when Hermes is on. Generate the API key, then the human types the other
two into `mise exec -- sops examples/complete/secrets.enc.yaml` in their own
terminal: `hermes.openrouter_api_key` and `hermes.telegram_bot_token`
(optional: `hermes.telegram.allowed_users`, comma-separated Telegram user IDs).

```bash
f=examples/complete/secrets.enc.yaml
tr -dc 'a-f0-9' </dev/urandom | head -c 64 | V="$(cat)" mise exec -- yq -n -o json 'strenv(V)' \
  | mise exec -- sops set --value-stdin "$f" '["hermes"]["api_server_key"]'
```

Check: `mise exec -- sops -d "$f" | mise exec -- yq '[.hermes.openrouter_api_key, .hermes.telegram_bot_token, .hermes.api_server_key] | map(select(. == null or . == "")) | length'`
prints `0`.
