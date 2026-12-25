---
name: changing-app-secrets
description: Use when a k8s-homelab app gains, changes or rotates a secret, password, API key, token, OIDC client secret or database URI; when adding or editing a SopsSecret (*.enc.yaml / *.yaml.example) or running `just secrets-init` / `sops set`; when a workload starts reading a new Secret or ConfigMap (secretKeyRef, envFrom, existingSecret, volume, subPath mount); or when a chart only offers split DB host/user/password settings.
---

# Changing app secrets

## Overview

App secrets live in Git only as encrypted `SopsSecret` CRs; the cluster
materialises them; workloads read them by reference and Reloader rolls the
workload when they change. Every change touches **all three**: the encrypted
value, its consumer wiring, and the Reloader annotation.

**Violating the letter of these rules is violating the spirit.**

## Hard rules

1. **SopsSecret only (ADR-005).** Encrypted `SopsSecret` CRs
   (`isindir.github.com/v1alpha3`) under Argo-synced paths — not encrypted
   plain `Secret` YAML (that is KSOPS). Apps read the materialised Secret via
   `secretKeyRef` / `envFrom` / `existingSecret`. **Never** a password, key or
   token in Helm values, ConfigMaps or Terraform, not even "for tonight".
   Exceptions are closed:
   [docs/agents/secret-exceptions.md](../../../docs/agents/secret-exceptions.md).
   Ask before adding one.
2. **One database URI.** `postgresql://user:password@host:port/db[?params]` in
   one Secret key. Host, port, user and database name appear **nowhere else**
   (no `DB_HOST`, no host in app config, no init container or probe that
   assumes the CNPG service), so the app can move to another database by
   changing that one URI. The CNPG role Secret (`username` / `password`,
   `kubernetes.io/basic-auth`, label `cnpg.io/reload: "true"`) is CNPG's
   contract and stays as is. The chart only shows split settings? Look for a
   URI path first (`DATABASE_URL` env, extra env, or `app-template` like
   One-Time Secret). Still none → **ask the owner**; until then ship the app
   disabled, never the split values "for now".
3. **Reloader (ADR-015), complete list.** `autoReloadAll` is false: a workload
   rolls only for objects its own annotation names. On the **workload
   metadata** (Deployment / StatefulSet / DaemonSet, not the pod template;
   app-template: `controllers.<name>.annotations`):
   `secret.reloader.stakater.com/reload: "a,b"` and
   `configmap.reloader.stakater.com/reload: "c,d"`. Whenever you touch
   either annotation, make it list **every** Secret / ConfigMap the workload
   reads — enumerate them (step 3 below), do not just append the new one.
   No `reloader.stakater.com/auto`, `search` or `match`. Reloader watches only
   `homepage`, `platform-apps`, `atuin`, `coder`, `pocket-id`, `vaultwarden`, `jellyfin`; add a namespace
   to `argocd/platform/reloader/values.yaml` only if it always exists
   (`scripts/check-reloader-namespaces.sh`).

## Recipes

Run everything through `mise exec --` (or an activated shell) (sops, yq, gomplate). Never echo a
secret, put it on a command line, or paste it into chat: read it with
`read -rs VAR` and pass it on stdin.

**Change or add one value in an existing SopsSecret**

```bash
read -rs VAL && export VAL
yq -n -o=json 'strenv(VAL)' | sops set --value-stdin <file>.enc.yaml \
  '["spec"]["secretTemplates"][0]["stringData"]["<KEY>"]'
unset VAL
git diff --stat      # only that .enc.yaml: one ENC[...] value + sops mac/lastmodified
```

A **new** key also goes into the sibling `*.yaml.example` template (helpers in
`scripts/secrets-init.lib.tmpl`, checked by `scripts/check-secret-templates.sh`).

**Rotate a database password** — two files, one password:

| File | Key | Value |
|---|---|---|
| `argocd/<app>/sopssecret-postgresql-<app>-role.enc.yaml` | `password` | raw password |
| `argocd/apps/<app>/secrets/sopssecret-<app>*.enc.yaml` | the URI key | URI with the **URL-encoded** password (`yq '... (strenv(PW)\|@uri)'`) |

Keep the URI's host, port, database and params as they are (check the masked
current value first). Then verify that the decoded URI password equals the
role password.

**New SopsSecret for an app** — `argocd/apps/<app>/secrets/` (wired by the
row's `secretsPath`), a `*.yaml.example` template plus the `*.enc.yaml` from
`just secrets-init` (it never overwrites existing files). Role and URI built
from the same `password "<app>"` id in one run. Then: bump the template count
in `scripts/test-secrets-init.sh`, list `<APP>_DATABASE_URI` in the header of
`scripts/secrets-init.sh`, add the Secret to the table in
`docs/sops-age-secrets.md`.

**Reloader annotation — enumerate, then write**

```bash
# every Secret / ConfigMap the workload reads (render the chart first for Helm apps)
yq '.. | select(has("secretKeyRef")) | .secretKeyRef.name' <manifest>
yq '.. | select(has("configMapKeyRef")) | .configMapKeyRef.name' <manifest>
yq '.. | select(has("secretRef")) | .secretRef.name' <manifest>         # envFrom
yq '.. | select(has("configMapRef")) | .configMapRef.name' <manifest>   # envFrom
yq '.. | select(has("secret")) | .secret.secretName' <manifest>
yq '.. | select(has("configMap")) | .configMap.name' <manifest>
```

The annotation lists exactly that set (plus chart `existingSecret` values).
A `subPath` mount never updates in a running pod — without the annotation the
change does not show up at all.

## Prove it

**REQUIRED SUB-SKILL:** `testing-app-changes` — for a Secret change: same UID
as the baseline (updated in place), data hash = `sops -d` value, Reloader
rolled the workload, the app uses the new value (old DB password rejected).

## Red flags — STOP

| Thought | Reality |
|---|---|
| "Put it in values for tonight, clean up later" | Git history is permanent; "later" means revoking the key. SopsSecret now. |
| "The chart README only has host/user/password" | Look for a URI path; else ask and ship disabled. |
| "I'll add only the new ConfigMap to the annotation" | List everything the workload reads; a missing name never rolls. |
| "Other ConfigMaps missing from the annotation are out of scope" | You are editing that annotation: fix the list in the same change. |
| "Change the role password; the URI can follow" | Both files in one commit, same password, URI encoded. |
| "`just secrets-init` will regenerate it" | It skips existing files; use `sops set`. |
| "Paste the key here and I'll set it" | Secrets go through `read -rs`, never chat or argv. |
