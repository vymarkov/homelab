# Coder (self-hosted workspaces)

See [ADR-007](decisions/ADR-007-coder-platform-k8s.md). Coder server Helm is
Argo CD (`platform-coder`) on shared CNPG PostgreSQL. **ACCESS_URL**, OIDC
issuer, and Tailscale Ingress are Terraform-owned (`coder_enabled`).

## Packaging

| Piece | Location |
| --- | --- |
| Namespace + ConfigMap `coder-public` + Ingress | `terraform/coder.tf` (`coder_enabled`) |
| Database CR + role `SopsSecret` | `argocd/coder/` |
| CNPG managed role | `argocd/platform/cnpg-cluster/values.yaml` (`coder`) |
| App secrets (DB URL, OIDC client) | `argocd/apps/coder/secrets/` |
| Helm values | `argocd/apps/coder/values.yaml` |
| Toggles | `argocd/config/features.yaml` |

Chart: `https://helm.coder.com/v2` `coder` (pin in `features.yaml`). UI login
is Pocket ID OIDC only (`CODER_DISABLE_PASSWORD_AUTH=true`, no GitHub UI
login). External auth / private `git clone` is still out of scope.

`CODER_ACCESS_URL` formula (same as Argo CD / Pocket ID TF):

`https://coder${ts_suffix}.{tailnet_network_name}.ts.net`

OIDC redirect URI:

`{CODER_ACCESS_URL}/api/v2/users/oidc/callback`

Issuer: Pocket ID `APP_URL` (also written to ConfigMap as
`CODER_OIDC_ISSUER_URL`). Do **not** replace this with an in-cluster Service
URL — OIDC issuer must match Pocket ID’s advertised MagicDNS `APP_URL`.

## In-cluster MagicDNS (OIDC discovery from pods)

Coder pods must fetch
`https://pocket-id.…ts.net/.well-known/openid-configuration`. Pods are not on
the tailnet, so MagicDNS `100.x` addresses time out unless the cluster hairpins
Tailscale Ingress:

| Piece | Where |
| --- | --- |
| Ingress annotation `tailscale.com/experimental-forward-cluster-traffic-via-ingress` | All TF Tailscale Ingresses (`local.tailscale_ingress_annotations`) |
| `DNSConfig/ts-dns` nameserver at ClusterIP **`10.96.0.20`** | `terraform/tailscale-dns.tf` |
| CoreDNS `ts.net` forward → that IP | `terraform-talos/coredns.tf` (Talos owns CoreDNS; stock Talos CoreDNS disabled) |
| Namespace PSA `privileged` on `tailscale-system` | `kubernetes_labels_v1.tailscale_system_psa` — hairpin proxies need privileged/sysctler |

Hairpin Ingress proxies run non-userspace Tailscale and **fail to schedule** if
`tailscale-system` is under Pod Security **baseline** (see STS
`FailedCreate` / privileged). Enforce `privileged` on that namespace.

**Apply order (brownfield):**

1. `terraform -chdir=terraform apply` — DNSConfig + Ingress annotations.
2. Confirm: `kubectl get dnsconfig ts-dns -o jsonpath='{.status.nameserver.ip}'` → `10.96.0.20`.
3. `terraform -chdir=terraform-talos apply` — CoreDNS cutover (short DNS blip).
4. Verify from `coder` namespace, then restart Coder if needed:

```bash
kubectl -n coder run -it --rm dns-test --image=busybox --restart=Never -- \
  nslookup pocket-id.tailc64409.ts.net
# expect Ingress proxy Pod IP, not 100.x

kubectl -n coder run -it --rm curl-test --image=curlimages/curl --restart=Never -- \
  curl -sS -o /dev/null -w '%{http_code}\n' \
  https://pocket-id.tailc64409.ts.net/.well-known/openid-configuration
```

Both roots share `var.tailscale_nameserver_cluster_ip` (default `10.96.0.20`).
Keep them equal.

## Enable order

1. `terraform apply` with `coder_enabled=true` so ConfigMap + Ingress exist.
2. Enable `platform-coder-database` (wave **4**); wait until `Database/coder`
   is `applied: true` and secret `postgresql-coder-role` exists.
3. Enable `platform-coder-secrets` (wave **5**); confirm Secrets `coder-db-url`
   and `coder-oidc` in namespace `coder`.
4. Register Pocket ID OIDC client (callbacks above); store id/secret in the
   `coder-oidc` `SopsSecret`.
5. Ensure MagicDNS hairpin (section above) works before relying on OIDC.
6. Enable `platform-coder` (wave **10**).

## Out of scope here

Coder external auth (GitHub App / user OAuth), interim PAT, first template /
quotas / wildcard workspace DNS.
