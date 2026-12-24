# ADR-037 rollout — Pocket ID OIDC clients and groups via pocket-id-operator

- ADR: [ADR-037](../decisions/ADR-037-pocket-id-operator.md) (Accepted, owner,
  2026-12-23)
- Implementation PR: Forgejo `vymarkov/homelab`, branch `t3/adr-037-operator-impl`
  (link in the PR description; unmerged)
- Target release: pending until a tag is published.

## Scope

**Starting point:** module revision `<OLD_REV>` at release v0.7.0 or later
(ADR-055 applied: Pocket ID `v3.3.0` live, Terraform provider
`pocket-id/pocketid 3.x`, state holds the Layer 3 `pocketid_client`,
`pocketid_group` and `kubernetes_secret_v1.*_oidc` resources).

**Target:** module revision `<NEW_REV>` (the merge commit of this PR):
pocket-id-operator (Argo CD row `platform-pocket-id-operator`, chart `1.2.0`,
image pinned by digest) manages the same clients and groups with the same
client ids. Each app carries its own group and client CR in its own values
(Coder, Backstage, Forgejo, OneTimeSecret, Vaultwarden, T3 relay); LiteLLM
carries its in the wrapper chart `helm/charts/litellm` and Hermes in the
hermes-roster ApplicationSet's `templatePatch`. The local chart
`helm/charts/pocket-id-clients` (row `platform-pocket-id-clients`) keeps the
`PocketIDInstance` and the clients of Argo CD and Homepage.
Group CRs live next to their client CR.

**What changes in the module**

- `terraform/pocketid-oidc.tf` holds only `removed { destroy = false }` blocks
  for 11 groups, 11 clients, 7 `*_oidc` Secrets and the OneTimeSecret cookie
  `random_password`. A consumer forgets them; nothing is deleted.
- Variable `pocketid_oidc_enabled` is **removed**: Pocket ID OIDC is part of the
  platform (owner decision, 2026-12-24). Both operator rows are on in
  `features.yaml` and Argo CD SSO is always configured. A client CR comes with
  its app: an app's own row renders it, the central chart renders Argo CD and
  Homepage from `local.pocketid_clients` (each app's own `var.<app>_enabled`).
- New input `pocketid_adopt_existing_secrets` (default `false`): while it is
  `true` every client CR gets `storeClientSecret: false` (step 5).
- Argo CD reads its client secret from Secret `argocd-oidc`
  (`$argocd-oidc:client_secret`) instead of the Helm value
  `oidc.pocketid.clientSecret`.
- OneTimeSecret reads `OAUTH2_PROXY_COOKIE_SECRET` from Secret
  `onetimesecret-cookie` (new SopsSecret / ExternalSecret) instead of
  `onetimesecret-oidc` key `cookie_secret`.
- `just provision` no longer waits for Pocket ID: Terraform does not call it.

**Breaking**

- Module inputs and outputs removed: `pocketid_oidc_enabled`,
  `pocketid_base_url_override`, outputs
  `pocketid_coder_client_id`, `pocketid_coder_client_secret`. Remove them from
  your root module.
- `pocketid_api_token` stays: it is the `STATIC_API_KEY` Secret the operator and
  Pocket ID use.
- Each confidential consumer (Coder, Homepage, Backstage, OneTimeSecret,
  Vaultwarden, Forgejo, LiteLLM) restarts **once**: the operator adds keys
  (`issuer_url`, `token_url`, …) to its `*-oidc` Secret and Reloader (ADR-015)
  rolls it. OneTimeSecret keeps its sessions only if `onetimesecret-cookie`
  holds today's value (step 2).
- The operator's ClusterRole can read, write and delete every Secret in the
  cluster (like ESO, ADR-052). It lives in `pocket-id-operator-system`.
  [secret-exceptions.md](../agents/secret-exceptions.md) lists it.
- The unconfigured `pocketid` provider stays declared for **this release only**:
  Terraform refuses to plan an orphan without its provider configuration (found
  on the sandbox). It is never called. A later release drops it and the
  `removed` blocks.
- No downtime for logins in steps 1–6. Pocket ID itself is not touched.

New deployment (no Layer 3 state): nothing to migrate, see
[Greenfield](#greenfield).

## Prerequisites

Tools: `terraform` at the version in `mise.toml`, `kubectl`, `age`, `sops`,
`pg_dump` / `pg_restore` (run them inside the CNPG primary pod).

Access and state:

- The consumer root module (the directory that runs `terraform plan`/`apply`
  for this deployment) and the kubectl context of the target cluster. Never run
  Terraform from this repository's `terraform/`.
- Pocket ID healthy on `v3.3.0` (ADR-055 rollout done, a full plan shows no
  change).
- Cluster-wide Secret access for a new operator is acceptable to you (see
  Breaking).

Backups (required; no copy, no cutover). Print no values:

1. `terraform state pull`, encrypted with age to your key, kept off the cluster,
   plus the current `.terraform.lock.hcl`.
2. `pg_dump -Fc` of database `pocketid` from the CNPG primary **with owners**,
   encrypted the same way (restore recipe: ADR-055 rollout, Recovery). It is a
   safety net; the cutover does not change the database schema.
3. An inventory of every live client, group and each client's secret prefix
   (the first characters Pocket ID shows, never the value): id, name, public,
   PKCE, callback URLs, logout URLs, allowed groups, group names and friendly
   names. You compare it after step 5.

## Upgrade

Run Terraform from the **consumer root module**. Stop other Terraform runs on
that state until step 6 ends.

1. **Freeze the code revision before merge.** In the consumer root set
   `argocd_code_revision = "<OLD_REV_SHA>"` and apply, so merging this PR
   changes nothing. (It pins every app on that revision until step 5.)
2. **Make the OneTimeSecret cookie Secret ready.** Put today's value in your
   secrets source as `onetimesecret-cookie`, key `cookie_secret`:
   - read it (do not print it):
     `kubectl -n platform-apps get secret onetimesecret-oidc -o jsonpath='{.data.cookie_secret}' | base64 -d`
   - ESO backend (ADR-052): add
     `sopssecret-onetimesecret-cookie.enc.yaml` (template:
     `argocd/apps/onetimesecret/secrets/sopssecret-onetimesecret-cookie.yaml.example`,
     use `sops set` as in the `changing-app-secrets` skill) to your private
     secrets repo; the ExternalSecret
     `argocd/apps/onetimesecret/externalsecrets/externalsecret-onetimesecret-cookie.yaml`
     reads it.
   - SOPS backend: the same SopsSecret under `argocd/apps/onetimesecret/secrets/`
     of your Git source.

   It is only read once step 5 syncs the new OneTimeSecret values, so a missing
   Secret stops OneTimeSecret at step 5, not before.
3. **Label the existing Secrets and create `argocd-oidc`** (the operator keeps a
   Secret's value only when it carries the label and has no other owner):

   ```bash
   for s in coder/coder-oidc homepage/homepage-oidc platform-apps/backstage-oidc \
            platform-apps/onetimesecret-oidc vaultwarden/vaultwarden-oidc \
            platform-apps/forgejo-oidc platform-apps/litellm-oidc; do
     kubectl -n "${s%%/*}" label secret "${s##*/}" managed-by=pocket-id-operator --overwrite
   done   # skip the ones your deployment does not have
   val=$(kubectl -n argocd get secret argocd-secret -o jsonpath='{.data.oidc\.pocketid\.clientSecret}')
   test -n "$val"
   kubectl -n argocd apply -f - <<YAML
   apiVersion: v1
   kind: Secret
   metadata:
     name: argocd-oidc
     namespace: argocd
     labels:
       app.kubernetes.io/part-of: argocd
       managed-by: pocket-id-operator
   data:
     client_secret: $val
   YAML
   ```

   Argo CD only reads a Secret labelled `app.kubernetes.io/part-of: argocd`.
4. **Terraform apply with the new module and the OLD code revision.** Bump the
   module source to `<NEW_REV>`, keep `argocd_code_revision = "<OLD_REV_SHA>"`:

   ```bash
   terraform init -input=false
   terraform plan -input=false -out=cutover.plan
   terraform show cutover.plan
   ```

   The plan must be exactly: `helm_release.argocd` and
   `kubernetes_manifest.argocd_root` updated in place, and every Layer 3
   `pocketid_*`, `*_oidc` Secret and cookie `random_password` "will no longer be
   managed by Terraform, but will not be destroyed" (22 objects on the sandbox).
   Anything else (a create, destroy or replace, or a change to a `pocketid_*`
   object) stops the rollout. Then `terraform apply -input=false cutover.plan`.

   Check: a second plan shows `No changes`; `kubectl -n argocd get application
   root` is Synced on the old revision; Pocket ID clients and groups equal your
   inventory; an Argo CD browser login through Pocket ID works (it now reads
   `argocd-oidc`).
5. **Adopt.** Bump `argocd_code_revision` to `<NEW_REV_SHA>` **and** set
   `pocketid_adopt_existing_secrets = true` in the module call:

   ```bash
   terraform plan -input=false -out=adopt.plan      # only kubernetes_manifest.argocd_root changes
   terraform apply -input=false adopt.plan
   kubectl -n argocd annotate application root argocd.argoproj.io/refresh=hard --overwrite
   kubectl get pocketidinstances,pocketidusergroups,pocketidoidcclients -A   # all READY=True
   ```

   `storeClientSecret: false` makes the operator keep the secret value already in
   each Secret and never mint one. Stop and go to Recovery if a client is not
   Ready after a few minutes, a Secret hash changed, or a login fails. Check,
   with the inventory from the Prerequisites: client ids, allowed groups,
   callbacks, logout URLs, PKCE and client type equal; each client secret prefix
   unchanged; each Secret kept its UID and gained the owner reference; every
   confidential consumer restarted once; a real login works per consumer (a
   group member is accepted, a non-member refused); OneTimeSecret still accepts a
   session opened before the step.
6. **Back to normal.** Remove `pocketid_adopt_existing_secrets` (default `false`)
   and apply: the plan is again only `argocd_root`; Secrets, UIDs and hashes
   stay.
7. **Later release.** After every deployment has applied this module, the
   unconfigured `pocketid` provider and the `removed` blocks can go.

Membership of the groups stays in the Pocket ID UI (`spec.users` is unset).
Rotation is by hand only (`clientSecretRotation` is off): annotate the client CR
`pocketid.internal/regenerate-client-secret=true`; the operator then writes a new
secret into the Secret, Reloader restarts the consumer, and the old secret is
retired. Not tested here; read the operator's release notes first.

### Greenfield

No migration. Use `<NEW_REV>` with the apps' own flags in the first full apply;
there is no OIDC switch. Terraform does not wait for Pocket ID; Argo
CD syncs `platform-pocket-id-operator`, then `platform-pocket-id-clients`, which
retries until the CRDs exist. Put a new random `onetimesecret-cookie` in your
secrets source (k3d: `examples/complete/secrets/sopssecret-onetimesecret-cookie.enc.yaml`
is shipped). Clients end `Ready` once their groups exist; consumers with a
required `secretKeyRef` wait for their Secret; Argo CD keeps the local `admin`
login until `argocd-oidc` exists. Add users to the groups in the Pocket ID UI.

## CR placement amendment (step 6, owner 2026-12-24)

The CRs moved from the central chart to their apps: LiteLLM into a local
wrapper chart (`helm/charts/litellm`: litellm-helm vendored as its child, the
parent templates the CRs from the cluster parameters), Hermes into the
hermes-roster ApplicationSet's `templatePatch` (same `extraResources` list as
the API Ingress). The central chart keeps the `PocketIDInstance` plus Argo CD
and Homepage. Moving a CR between Applications is safe: every CR carries
`argocd.argoproj.io/sync-options: Prune=false,Delete=false`, so the app that
stops carrying it leaves it in the cluster and the new owner adopts it through
server-side apply — nothing is deleted in Pocket ID or recreated with a fresh
secret. Rollback is the reverse move with the same guarantee. Verify with
`scripts/check-pocket-id-clients.sh` (every placement), `check-litellm.sh` and
`check-homepage-appset.sh` (the roster render); on the sandbox, the client CR
changes its owning Application and Pocket ID keeps the same client.

## Verification

| Stage | Pass | Stop |
| --- | --- | --- |
| Before step 4 | Backups taken, Secrets labelled, `argocd-oidc` exists, `onetimesecret-cookie` source ready | Any backup missing |
| After step 4 | Plan was only 2 changes + the forget list; second plan `No changes`; clients and groups equal the inventory; Argo CD SSO works | A `pocketid_*` change, create or destroy |
| After step 5 | Every CR `READY=True`; client ids, allowed groups, callbacks, logout URLs, PKCE, type, secret prefixes equal; Secret UIDs and `client_id` / `client_secret` hashes unchanged; each confidential consumer restarted once; a real login per consumer; OneTimeSecret session survives | Not Ready after a few minutes; a changed hash; a refused member |
| After step 6 | Plan is only `argocd_root`; Secrets unchanged | A rotated secret |
| Operator down | `kubectl -n pocket-id-operator-system scale deploy/pocket-id-operator --replicas=0` (pause the Argo CD controller first): logins still work | A login fails |

Evidence: the PR's **Live k3d verification** comment, from `homelab-sandbox-103`
(prod plan: Layer 3 baseline → steps 2–6, both rollback variants, re-adoption)
and from a disposable k3d cluster (greenfield). Steps that need your production
data (backups, inventory, your secrets repo) are
consumer-specific and **not** covered by it.

## Recovery

Do not run Terraform in between; pause the Argo CD controller first
(`kubectl -n argocd scale statefulset/argocd-application-controller --replicas=0`;
every app stops reconciling, scale it back to 1 afterwards).

- **Before step 5** (steps 3–4 done): nothing changed in Pocket ID. Restore the
  encrypted state copy and the old module source and lockfile, and roll the Argo
  CD Helm release back (step 6 below explains why); the forgotten objects come
  back into state as they were. Delete the labels and `argocd-oidc` only if you
  want a clean tree.
- **After step 5, keeping the clients** (the operator only stops managing):
  `kubectl -n pocket-id-operator-system scale deploy/pocket-id-operator --replicas=0`.
  Clients, groups and Secrets stay; logins keep working; only changes stop.
  Verified on the sandbox.
- **After step 5, leaving the operator:**
  1. Pause the Argo CD controller; before scaling it back, set `enabled: "false"`
     for both operator rows in your features overlay and remove the CRs from the
     apps' values (or pin a revision without them).
  2. Delete the `PocketIDInstance` first (client and group finalizers then
     release without calling Pocket ID).
  3. Remove `ownerReferences` from every credentials Secret so it survives:
     `kubectl -n <ns> patch secret <name> --type=json -p '[{"op":"remove","path":"/metadata/ownerReferences"}]'`.
  4. Delete the client CRs, then the group CRs **while the operator still runs**
     (it releases their finalizers; with the operator stopped they hang).
  5. Scale the operator to 0, then delete its namespace
     `pocket-id-operator-system`, the `pocketid.internal` CRDs and its
     ClusterRole / ClusterRoleBinding (Argo CD keeps them when the row goes).
  6. Restore the encrypted Terraform state copy with the old module source and
     lockfile (`terraform state push -force <copy>`, `terraform init`; a copy
     from before ADR-055 also needs its `replace-provider`). **Then roll the Argo
     CD Helm release back** to its revision from before step 4
     (`helm -n argocd history argocd`, `helm -n argocd rollback argocd <rev> --wait`):
     the Helm provider compares with the state, so the plan shows no change for
     `helm_release.argocd` while the live release still reads `argocd-oidc`.
     Plan, apply (the `*-oidc` Secrets get their Terraform data back, including
     `cookie_secret`), resume Argo CD, delete `argocd-oidc`. If a secret changed
     since that copy, it is stale and `terraform import` does not return a
     secret: recreate that client in Terraform and update its consumer.

  All six steps were verified on the sandbox (2026-12-24): clients and groups
  unchanged in Pocket ID, Secrets back to their original data (same UID and
  value hashes), logins and an OneTimeSecret session opened before the cutover
  still worked. Before step 6, resuming Argo CD with the rows still on
  re-adopted everything.
- **Irreversible:** an operator-minted secret exists only in its Secret. A
  client deleted through a CR is deleted in Pocket ID.

Downgrading the module alone does not restore the forgotten state.
