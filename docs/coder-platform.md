# Coder (self-hosted workspaces)

See [ADR-007](decisions/ADR-007-coder-platform-k8s.md). Coder server Helm is
Argo CD (`platform-coder`) on shared CNPG PostgreSQL. **ACCESS_URL**, OIDC
issuer, and Tailscale Ingress are Terraform-owned (`coder_enabled`).

## Packaging

| Piece | Location |
| --- | --- |
| Namespace + ConfigMap `coder-public` + Ingress | `terraform/coder.tf` (`coder_enabled`) |
| Workspace namespace + `coderd_template` | `terraform/coder-workspaces.tf` (`coder_enabled` / `coder_template_enabled`) |
| Template source tree | `coder/templates/kubernetes/` |
| Pocket ID group `coder-users` + OIDC client `coder` + `Secret/coder-oidc` | `terraform/pocketid-oidc.tf` (`pocketid_oidc_enabled` + `coder_enabled`) |
| GitHub App external auth + `Secret/coder-github-external-auth` | `terraform/coder.tf` (`coder_external_auth_enabled`) |
| Dev Container GHCR pull PAT + `Secret/coder-devcontainer-ghcr` | TF (ADR-011 implement PR; `coder-workspaces`) |
| Database CR + role `SopsSecret` | `argocd/coder/` |
| CNPG managed role | `argocd/platform/cnpg-cluster/values.yaml` (`coder`) |
| App secrets (DB URL only) | `argocd/apps/coder/secrets/` (`coder-db-url` SopsSecret) |
| Helm values | `argocd/apps/coder/values.yaml` |
| Toggles | `argocd/config/features.yaml` |

Chart: `https://helm.coder.com/v2` `coder` (pin in `features.yaml`). UI login
is Pocket ID OIDC only (no GitHub UI login —
`CODER_OAUTH2_GITHUB_DEFAULT_PROVIDER_ENABLE=false`). Private `git clone`:
[ADR-009](decisions/ADR-009-coder-github-external-auth.md) (GitHub App external
auth; CE: one provider; nested DinD Dev Container). Faster default-branch
starts via CI prebuild / `cacheFrom` on GHCR:
[ADR-011](decisions/ADR-011-coder-devcontainer-ghcr-prebuild.md).

`CODER_ACCESS_URL` formula (same as Argo CD / Pocket ID TF):

`https://coder${ts_suffix}.{tailnet_network_name}.ts.net`

OIDC redirect URI:

`{CODER_ACCESS_URL}/api/v2/users/oidc/callback`

(default callback list: `var.pocketid_coder_callback_urls`)

Issuer: Pocket ID `APP_URL` (also written to ConfigMap as
`CODER_OIDC_ISSUER_URL`). Do **not** replace this with an in-cluster Service
URL — OIDC issuer must match Pocket ID’s advertised MagicDNS `APP_URL`.

OIDC client credentials are **not** in Git. Terraform Layer 3 creates Pocket
ID group **`coder-users`** + client **`coder`**, and seeds cluster
`Secret/coder-oidc` (`client_id` / `client_secret`) so multi-cluster applies
do not require editing encrypted SopsSecrets. Add humans to **coder-users**
in the Pocket ID UI or they cannot use the restricted client.

## In-cluster MagicDNS (OIDC discovery from pods)

Coder pods must fetch
`https://pocket-id.…ts.net/.well-known/openid-configuration`. Pods are not on
the tailnet, so MagicDNS `100.x` addresses time out unless the cluster hairpins
Tailscale Ingress:

| Piece | Where |
| --- | --- |
| Ingress annotation `tailscale.com/experimental-forward-cluster-traffic-via-ingress` | All TF Tailscale Ingresses (`local.tailscale_ingress_annotations`) |
| `DNSConfig/ts-dns` nameserver at ClusterIP **`10.96.0.20`** | `terraform/tailscale-dns.tf` |
| CoreDNS `ts.net` forward → that IP | Cluster CoreDNS config (managed externally) |
| Namespace PSA `privileged` on `tailscale-system` | `kubernetes_labels_v1.tailscale_system_psa` — hairpin proxies need privileged/sysctler |

Hairpin Ingress proxies run non-userspace Tailscale and **fail to schedule** if
`tailscale-system` is under Pod Security **baseline** (see STS
`FailedCreate` / privileged). Enforce `privileged` on that namespace.

**Apply order (brownfield):**

1. `terraform -chdir=<deployment-root> apply` — DNSConfig + Ingress annotations.
2. Confirm: `kubectl get dnsconfig ts-dns -o jsonpath='{.status.nameserver.ip}'` → `10.96.0.20`.
3. Verify from `coder` namespace, then restart Coder if needed:

```bash
kubectl -n coder run -it --rm dns-test --image=busybox --restart=Never -- \
  nslookup pocket-id.<tailnet>.ts.net
# expect Ingress proxy Pod IP, not 100.x

kubectl -n coder run -it --rm curl-test --image=curlimages/curl --restart=Never -- \
  curl -sS -o /dev/null -w '%{http_code}\n' \
  https://pocket-id.<tailnet>.ts.net/.well-known/openid-configuration
```

Both roots share `var.tailscale_nameserver_cluster_ip` (default `10.96.0.20`).
Keep them equal.

## Enable order

1. `terraform apply` with `coder_enabled=true` so ConfigMap + Ingress exist.
2. Enable `platform-coder-database` (wave **4**); wait until `Database/coder`
   is `applied: true` and secret `postgresql-coder-role` exists.
3. Enable `platform-coder` (wave **10**); its Application also syncs the
   SopsSecret from `secretsPath` (`argocd/apps/coder/secrets`). Confirm Secret
   `coder-db-url` in namespace `coder` (DB URI SopsSecret only; there is no
   separate `platform-coder-secrets` Application since #119).
4. Layer 3: `pocketid_oidc_enabled=true` + apply — creates group **coder-users**,
   client **coder**, and TF-managed `Secret/coder-oidc`. Add humans to
   **coder-users** in Pocket ID. If a UI client `coder` already exists, import
   or delete it first (see [oidc-pocket-id.md](oidc-pocket-id.md)).
5. Ensure MagicDNS hairpin (section above) works before relying on OIDC.
6. Enable `platform-coder` (wave **10**).

## External auth (private GitHub) — ADR-009

UI login stays Pocket ID. Clone credentials are a **GitHub App** wired as Coder
external auth (`CODER_EXTERNAL_AUTH_0_*`, id `primary-github`).

### Create the GitHub App

Follow the runbook in
[ADR-009](decisions/ADR-009-coder-github-external-auth.md#creating-the-github-app):

- Callback: `{CODER_ACCESS_URL}/external-auth/primary-github/callback`
- Contents Read (Write if push); Metadata Read; webhooks off
- Install on the account/org that owns private repos; make App public if other
  humans will Link GitHub
- Note app slug for `https://github.com/apps/<slug>/installations/new`

### Wire credentials (TF)

```hcl
coder_external_auth_enabled    = true
coder_github_app_client_id     = "Iv...."
coder_github_app_client_secret = "...."
coder_github_app_install_url   = "https://github.com/apps/<slug>/installations/new"
```

Encrypt with `sops <deployment-root>/terraform.enc.tfvars` (private `homelab-infra` repo), then apply. TF seeds
`Secret/coder-github-external-auth` and adds `CODER_EXTERNAL_AUTH_0_ID` /
`TYPE` / `APP_INSTALL_URL` to ConfigMap `coder-public`. Helm reads client
id/secret via `secretKeyRef` (`optional: true` until the Secret exists).

### Install + Link

1. Open Coder UI → account external auth (or workspace create prompt).
2. Use **Install GitHub App** (from `APP_INSTALL_URL`) if needed, then **Link
   GitHub**.
3. Confirm linking succeeds before creating a workspace from template
   **kubernetes** (`optional = false` on `coder_external_auth`).

### Privileged workspaces

Published template (ADR-009): privileged `docker:dind` sidecar; home PVC at
`/home/coder` on **both** `dev` and `docker-sidecar` (bind mounts are
resolved by the DinD daemon); repo `.devcontainer` uses
**docker-outside-of-docker** against the sidecar sock. Open attaches to the
outer agent — use the Dev Container sub-agent for the real tools.

Namespace `coder-workspaces` must enforce PSA **privileged** (Terraform on
`kubernetes_namespace_v1.coder_workspaces`). Baseline blocks pod create with
`privileged (container "…" …)`. See
[Pod Security Admission](rsa/pod-security-admission.md) and
[ADR-008](decisions/ADR-008-coder-templates-k8s.md) Decision §4 / §7.

## Templates / workspaces

See [ADR-008](decisions/ADR-008-coder-templates-k8s.md) and
[ADR-009](decisions/ADR-009-coder-github-external-auth.md). Workspaces land
in Terraform-owned namespace **`coder-workspaces`**. Helm values grant the
Coder ServiceAccount Role/RoleBinding there
(`coder.serviceAccount.workspaceNamespaces` in `argocd/apps/coder/values.yaml`).
Template source: `coder/templates/kubernetes/` (home disk 64–128 Gi,
`storage_class_name = local-path`, `use_kubeconfig = false`; GitHub external
auth + default auto-clone + DinD sidecar + `coder_devcontainer`). Publish with
the Coder CLI (`coder templates push`) after `platform-coder` is Healthy.
`coderd_template` in `terraform/coder-workspaces.tf` is commented out until
an ordered apply (likely Terragrunt) can wait for that.

### Enable order (templates)

1. `coder_enabled = true` and apply — creates ns `coder` and
   `coder-workspaces`.
2. Argo sync `platform-coder` so Role/RoleBinding exist in
   `coder-workspaces`.
3. Wait until `platform-coder` is **Healthy**.
4. Push the template with the Coder CLI (`coder templates push`) from
   `coder/templates/kubernetes` while `platform-coder` is Healthy. Align the
   CLI with the server chart pin (e.g. `2.37.3`). `coderd_template` stays
   commented out in `terraform/coder-workspaces.tf`.
5. Complete **External auth** (above) before relying on private clone.
6. In the Coder UI, create a workspace from template **kubernetes** with home
   disk **64** Gi (and optionally **128** Gi). Default `git_repo` clones
   `k8s-homelab`; confirm pods/PVCs are in `coder-workspaces` on StorageClass
   `local-path`, and the DinD sidecar + `coder_devcontainer` start
   `.devcontainer` (Open on outer agent; use Dev Container sub-agent for tools).

### Verify

```bash
kubectl get ns coder-workspaces
kubectl -n coder-workspaces get role,rolebinding
kubectl get sc local-path
# after workspace create:
kubectl -n coder-workspaces get pvc,pod
kubectl -n coder-workspaces get pvc -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.spec.storageClassName}{"\t"}{.spec.resources.requests.storage}{"\n"}{end}'
# nested DinD: expect docker-sidecar (or similarly named) alongside the agent
kubectl -n coder-workspaces get pod -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{range .spec.containers[*]}{.name}{" "}{end}{"\n"}{end}'
```

## Dev Container GHCR prebuild (ADR-011)

Speeds up nested `coder_devcontainer` starts **without** envbuilder or Coder
Premium prebuilds.

**Status (configs + CI):** Repo layout and workflows are in Git. Thin
`.devcontainer/devcontainer.json` pins
`ghcr.io/vymarkov/k8s-homelab/devcontainer:master`. Bake source is
`.devcontainer/devcontainer.build.json` (`cacheFrom` the same package).
Workflow **Build DevContainer prebuild (Coder)**
(`.github/workflows/devcontainer-prebuild.yml`) pushes multi-arch
(`linux/amd64` + `linux/arm64`) `:master` + `sha-*` via native runners and
`devcontainers/ci/merge`. DevPod/Cursor workflow still publishes
`ghcr.io/vymarkov/k8s-homelab` from the build config (amd64-oriented today).

**Before thin pull works:** run that prebuild workflow once
(`workflow_dispatch` or push under `.devcontainer/**`). Until the private
package exists (and you can `docker login ghcr.io`), use the build config
locally / Coder `devcontainer_config` =
`.devcontainer/devcontainer.build.json`.

**CI auth:** workflows login with the native Actions **`GITHUB_TOKEN`**
(`username: ${{ github.actor }}`, job `permissions: packages: write`).
The repo secret **`GHCR_TOKEN` is unused** by these workflows and is **not**
deleted.

**One-time (owner):** those GHCR packages were first created outside Actions
(user PAT). Until each package grants this repository **Write** under
Package settings → **Manage Actions access**, `GITHUB_TOKEN` pushes stay
`denied: denied`. Packages:

- `ghcr.io/vymarkov/k8s-homelab`
- `ghcr.io/vymarkov/k8s-homelab/devcontainer`

New packages created by Actions inherit repo Write. Images also set
`org.opencontainers.image.source=https://github.com/vymarkov/k8s-homelab`
(Dockerfile `LABEL`; `docker/metadata-action` emits the same for the DevPod
workflow). `devcontainers/ci` has no `labels` input.

**Still TODO (ADR Accepted later):** TF `Secret/coder-devcontainer-ghcr` on
the DinD sidecar + nested `DOCKER_HOST` mitigation.

**Image name (required shape):**
`ghcr.io/<owner>/<repo>/devcontainer:<tag>`  
This lab: `ghcr.io/vymarkov/k8s-homelab/devcontainer:master` (and
`sha-<short>`; private). Thin config pins **`:master`**.

**Layout:**

| File | Role |
| --- | --- |
| `.devcontainer/devcontainer.json` | Thin `"image":` — day-to-day; prefer runtime hooks here |
| `.devcontainer/devcontainer.build.json` | Dockerfile + Features; CI + Coder rebuild + `cacheFrom` |

**Bootstrap (remaining):** CI image (done via workflow) → TF Secret → rely on
thin default in Coder. Nested container must use sidecar via `DOCKER_HOST`.
Recreate/rebuild workspaces to pick up a new `:master`.

### Enable (operators)

1. Dispatch **Build DevContainer prebuild (Coder)** (or wait for schedule /
   `.devcontainer` push) until
   `ghcr.io/vymarkov/k8s-homelab/devcontainer:master` exists.
2. Fine-grained GitHub PAT with Packages **read** on that private package
   (CI push uses `GITHUB_TOKEN`). Do **not** reuse Link GitHub /
   external-auth tokens.
3. Put the PAT in SOPS tfvars (names in a later implement PR); apply so TF
   seeds `Secret/coder-devcontainer-ghcr` into the DinD sidecar.
4. Create a workspace with thin `devcontainer.json` — expect GHCR pull, no
   cold Feature rebuild.
5. Rebuild / Feature iteration: set `devcontainer_config` to
   `.devcontainer/devcontainer.build.json`.

Rotate: new PAT → update tfvars → apply; revoke the old PAT on GitHub.

See [ADR-011](decisions/ADR-011-coder-devcontainer-ghcr-prebuild.md) and
[`.devcontainer/README.md`](../.devcontainer/README.md).

## Out of scope here

Quotas / wildcard workspace DNS / TrueNAS NFS successor for home disks.
