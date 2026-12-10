# ADR-050 rollout — Homepage MCP as an opt-in component

- ADR: [ADR-050](../decisions/ADR-050-homepage-mcp-consumer-opt-in.md)
- Implementation: [PR #187](https://github.com/vymarkov/k8s-homelab/pull/187)
- Target release: **pending (vX.Y.Z)** — the tag is assigned when the release
  containing `argocd/apps/homepage/components/mcp/` is published.

## Scope

Turns on the read-only Homepage MCP server (`/api/mcp`) for one consumer by
adding a kustomize `Component` and a consumer-owned token Secret. The base
`argocd/apps/homepage` stays off: nothing changes for consumers that do not
opt in.

- Affected components: the consumer's `app-homepage` overlay (in
  `homelab-infra`: `terraform-k8s/overlay/homepage/`).
- Breaking changes: none. No API, image or Terraform input changes here.
- Downtime: none expected. The first sync rolls the Homepage pod once
  (Reloader sees the new Secret); the old pod keeps serving until the new one
  is Ready.
- Configuration stays read-only: never set `HOMEPAGE_MCP_ALLOW_WRITE`
  (ADR-033/ADR-050).

## Prerequisites

- A release of this repository that contains
  `argocd/apps/homepage/components/mcp/`; the component `ref` and the base
  `ref` in the consumer overlay **must be the same tag**.
- The consumer has a healthy `homepage-oidc` Secret (`client_id`,
  `client_secret`). Without it `/api/mcp` answers `500`.
- The cluster's sops-secrets-operator can decrypt the consumer repo's
  SopsSecrets, and its age key is a recipient in that repo's `.sops.yaml`.
- Argo CD can read this repository. While it is private, the repo credential
  must already exist in the consumer's Argo CD (`repository not found` is a
  stop condition).
- `kustomize` v5.x locally (CI and the sandbox run v5.7.0).
- Generate a token, never paste it into chat, logs or Git:
  `openssl rand -base64 32` (32 bytes → 44 base64 characters; minimum 32
  characters).
- Backups/recovery: this change carries no data. The rollback in **Recovery**
  is a single commit revert.

Placeholders used below: `<CONSUMER_REPO>`, `<CONSUMER_ROOT>` (the root module
that consumes `terraform/`), `<TAG>` (the published release tag).

## Upgrade

Run everything in the consumer repository, from `<CONSUMER_ROOT>`.

1. Create the SopsSecret
   `terraform-k8s/overlay/homepage/sopssecret-homepage-mcp.enc.yaml`:

   ```yaml
   apiVersion: isindir.github.com/v1alpha2
   kind: SopsSecret
   metadata:
     name: homepage-mcp
     namespace: homepage
     annotations:
       argocd.argoproj.io/sync-wave: "-1"
       argocd.argoproj.io/sync-options: Replace=true
   spec:
     secretTemplates:
       - name: homepage-mcp
         stringData:
           HOMEPAGE_MCP_TOKEN: <token from `openssl rand -base64 32`>
   ```

   Encrypt it with that repo's `.sops.yaml` (`sops --encrypt --in-place`), or
   write the value through the `changing-app-secrets` procedure so it never
   lands on disk in plaintext.

2. Edit `terraform-k8s/overlay/homepage/kustomization.yaml`: bump the base
   `ref` to `<TAG>`, add the SopsSecret to `resources`, and add the component
   with the **same** ref:

   ```yaml
   resources:
     - https://github.com/vymarkov/k8s-homelab//argocd/apps/homepage?ref=<TAG>
     - sopssecret-homepage-mcp.enc.yaml

   components:
     - https://github.com/vymarkov/k8s-homelab//argocd/apps/homepage/components/mcp?ref=<TAG>
   ```

3. Build and inspect before committing:

   ```bash
   kustomize build terraform-k8s/overlay/homepage
   ```

   Expected: the Deployment has `HOMEPAGE_MCP_ENABLED=true`, a
   `HOMEPAGE_MCP_TOKEN` `secretKeyRef` to `homepage-mcp` (not `optional`), the
   Reloader annotations `homepage-auth,homepage-oidc,homepage-mcp` and
   `homepage,homepage-public`, the SopsSecret object, the consumer's own
   ConfigMap patches still applied, and **no** `HOMEPAGE_MCP_ALLOW_WRITE`.

4. Plan from the consumer root and confirm only the expected objects change:

   ```bash
   terraform plan   # source/ref and SopsSecret only; no unrelated diffs
   ```

   Stop if the plan shows additional resources, a new namespace or Ingress
   changes.

5. Commit, open the PR, merge. Argo CD syncs `app-homepage` from the overlay;
   no Terraform change is needed on the platform side beyond the overlay
   (the `argocd_app_source_overrides` wiring already exists).

## Verification

Stage 1 — build:

- `kustomize build` output matches step 3 above; stop on a build error.

Stage 2 — sync:

- `app-homepage` is `Synced`/`Healthy`; the Deployment rolls once and its pod
  becomes Ready. Stop if the pod is `CreateContainerConfigError` (Secret
  missing or in the wrong namespace) or `500` on requests (token shorter than
  32 characters).

Stage 3 — behaviour, from a tailnet host (the Host header must be
`HOMEPAGE_ALLOWED_HOST`, the `homepage-public` value):

```bash
TOKEN=...   # from the consumer's Secret; never echo it
curl -s -o /dev/null -w '%{http_code}\n' -X POST https://homepage.<tailnet>.ts.net/api/mcp
# 401 — was 404 before the component
curl -s -o /dev/null -w '%{http_code}\n' -X POST -H "Authorization: Bearer $TOKEN" \
  -H 'Content-Type: application/json' \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' \
  https://homepage.<tailnet>.ts.net/api/mcp
# 200 with the tool list
```

- `tools/call` `write_config_file` → "Writing is disabled".
- A wrong `Host` header → `400`.

Verified on k3d `homelab-sandbox-105` (see the PR #187 live-proof comment):
base 404, remote component through Argo CD, 401/405/200, wrong Host 400,
"Writing is disabled", placeholders not expanded, token rotation and ConfigMap
reload, short token 500, missing Secret `CreateContainerConfigError`, and the
rollback drill back to 404. The consumer-side Pocket ID/tailnet path is not
exercised in that run, and neither is SOPS delivery: the sandbox operator
could not decrypt the repo-encrypted SopsSecret, so the run used a throwaway
plain Secret (deleted with its test branch afterwards). The SOPS path is a
prerequisite above, not something that run proved.

## Recovery

1. Revert the overlay commit (remove the `components:` entry and the
   SopsSecret, restore the previous `ref`). `/api/mcp` returns `404` again and
   the base behaviour is unchanged.
2. If the token leaked, rotate it: new `openssl rand -base64 32`, re-encrypt
   the SopsSecret, apply; Reloader restarts the pod, and the old token stops
   working (`401`).
3. No data or state migration is involved, so there is nothing to restore.
   Reverting the `ref` bump alone is safe but does not by itself disable MCP:
   the `components:` line is what turns it on.
