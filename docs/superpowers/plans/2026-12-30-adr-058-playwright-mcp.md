# ADR-058 Playwright MCP Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans
> (or superpowers:subagent-driven-development) to implement this plan task by
> task. Repo skills: `adding-an-app`, `testing-app-changes`, `using-devpod`,
> `committing-and-pushing`, `terraform-skill`, `ponytail-review`,
> `writing-an-adr` (step 5). Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Agents that use LiteLLM `/mcp` get 24 browser tools from a Playwright
MCP pod that only the cluster network can reach; on for k3d, off in prod.

**Architecture:** One Argo row on `app-template` renders a ServiceAccount, a
Service and a Deployment. A k3d values overlay adds the LiteLLM upstream.
Terraform gains one allow rule that is off by default.

**Tech Stack:** `app-template` 4.6.2, Playwright MCP v0.0.88, `litellm-helm`
1.110.4, Terraform and `terraform test`, bash with `helm` and `yq` through mise.

**Spec:** [2026-12-30-adr-058-playwright-mcp-design.md](../specs/2026-12-30-adr-058-playwright-mcp-design.md)
(read its R1–R10 table and "Sandbox" first).
**Decision record:** [ADR-058](../../decisions/ADR-058-playwright-mcp.md).

## Global Constraints

- One PR from `t3/adr-058-playwright-impl`, on Forgejo. No merge without the
  owner's explicit approval. The ADR status line stays as it is.
- Prod stays off: no change to `features.prod.yaml`, the prod allowlists or
  `homelab-infra`.
- No Terraform app flag, no `variable` under `examples/`, no Ingress, Secret,
  ConfigMap, PVC, OIDC client or Homepage tile.
- Image: `mcr.microsoft.com/playwright/mcp:v0.0.88@sha256:e2b408bd18452f9fcdbdda0d00c8377c430aaa6525cdc647e06557e4ec240fd3`.
- URL: `http://app-playwright-mcp.platform-apps.svc.cluster.local:8931/mcp`.
- The prototype branch `t3/adr-058-playwright-prototype` is read-only input. The
  shims (`adr058-shim=true`) never enter Git.
- Use `homelab-sandbox-103` only. Do not open files on 101 or 102.
- Owner waiver (2026-12-30): T4, T11 and T13 are judged on `argocd_mcp` and
  `tailscale_mcp` only. `openrouter_mcp` (401) and `cloudflare_mcp` (403) are
  recorded as pre-existing failures. A client timeout still stops the work.
- Never print a LiteLLM key, a Secret value, an OTP or a LAN address.
- Commits: Conventional Commits, header ≤ 100 characters. The PR is not
  docs-only, so its head commit carries no skip marker.
- Run repo tools through `mise exec --`.

## Review Focus

1. The LiteLLM URL changes and `--allowed-hosts` does not: every call gets 403.
   Pinned by the args assertion in `check-playwright-mcp.sh` (Task 1).
2. One half is enabled without the other: a dead upstream slows `tools/list`.
   Pinned by the two k3d overlay assertions (Task 1).
3. NetworkPolicy is turned on and the selector does not match the pod: LiteLLM
   loses the browser. Pinned by the pod-label assertion (Task 1) and the
   Terraform test (Task 3).
4. The pod runs for weeks and output files fill the volume: the kubelet should
   evict and replace it, not leave it stuck. Measured in Task 8.
5. The row is disabled and the unauthenticated pod keeps running. Proven in
   Task 9, stated in the rollout plan.

## File map

| File | Change | Task |
| --- | --- | --- |
| `argocd/apps/playwright-mcp/values.yaml` | new | 1 |
| `argocd/apps/litellm/values-k3d.yaml` | new | 1 |
| `argocd/config/features.yaml`, `features.k3d.yaml` | row, overlay | 1 |
| `scripts/check-features-overlays.sh` | k3d allowlist and filters | 1 |
| `scripts/check-playwright-mcp.sh` | new | 1 |
| `scripts/check-litellm.sh` | second render | 2 |
| `.github/workflows/helm-charts.yaml` | run both checks | 2 |
| `terraform/network-policies.tf`, `terraform/tests/network_policies.tftest.hcl` | allow rule, test | 3 |
| `docs/decisions/ADR-058-playwright-mcp.md` | amendment | 4 |
| `TODO.md`, `.agents/skills/setup-cluster/apps.md`, `.agents/skills/adding-an-app/SKILL.md` | touchpoints | 4 |
| `docs/rollouts/ADR-058-playwright-mcp.md` | new | 10 |

---

### Task 1: Browser app and LiteLLM entry, on for k3d

**Files:** create `scripts/check-playwright-mcp.sh`,
`argocd/apps/playwright-mcp/values.yaml`, `argocd/apps/litellm/values-k3d.yaml`;
modify `argocd/config/features.yaml`, `argocd/config/features.k3d.yaml`,
`scripts/check-features-overlays.sh`.

**Produces:** row `app-playwright-mcp`; Service `app-playwright-mcp:8931`; pod
label `app.kubernetes.io/instance: app-playwright-mcp`; upstream `playwright_mcp`.

**Proves:** T1, static half of T9. Decisions 1–7, 9, 10.

- [ ] **Step 1: Write the failing check** (`chmod +x`). It was run against the
  values below and against 14 single-change breakages.

```bash
#!/usr/bin/env bash
# Static checks for Playwright MCP (ADR-058 T1, T9): renders app-template (version
# from the app-playwright-mcp row) with the repo values, and ties the Host
# allowlist to the LiteLLM upstream URL. Needs helm, yq and network for the chart.
set -euo pipefail
export LC_ALL=C  # stable sort order
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
fail() { echo "check-playwright-mcp: $*" >&2; exit 1; }
row() { yq -r ".[] | select(.name == \"app-playwright-mcp\") | .$1" argocd/config/features.yaml; }
want() { yq -e "$2" <<<"$1" >/dev/null 2>&1 || fail "$3"; }

[[ $(row enabled) == false && $(row namespace) == platform-apps && $(row createNamespace) == false ]] || fail "base row: off, platform-apps, no namespace creation"
[[ $(yq '.[] | select(.name == "app-playwright-mcp") | [has("pocketIdClient"), has("waitForCrds"), has("secretsPath"), has("homepage")] | any' argocd/config/features.yaml) == false ]] || fail "row must carry no OIDC, CRD, secrets or homepage key"
[[ $(yq '[.[] | select(.name == "app-playwright-mcp")] | length' argocd/config/features.prod.yaml) == 0 ]] || fail "prod stays off"
# The upstream and the browser are enabled together, or LiteLLM gets a dead upstream.
[[ $(yq '.[] | select(.name == "app-playwright-mcp") | .enabled' argocd/config/features.k3d.yaml) == true ]] || fail "k3d row must be on"
[[ $(yq '.[] | select(.name == "app-litellm") | .valueFiles // [] | join(",")' argocd/config/features.k3d.yaml) == values-k3d.yaml ]] || fail "k3d app-litellm must use values-k3d.yaml"

out=$(helm template app-playwright-mcp "$(row chart)" --repo "$(row chartRepo)" --version "$(row chartVersion)" -n platform-apps -f argocd/apps/playwright-mcp/values.yaml 2>"$work/err") || fail "helm template: $(cat "$work/err")"
[[ $(yq -N '.kind + "/" + .metadata.name' <<<"$out" | sort | paste -sd, -) == Deployment/app-playwright-mcp,Service/app-playwright-mcp,ServiceAccount/app-playwright-mcp ]] || fail "exactly Deployment, Service and ServiceAccount app-playwright-mcp"
want "$out" 'select(.kind == "Service") | ((.spec.type == "ClusterIP") and ((.spec.ports | length) == 1) and (.spec.ports[0].port == 8931))' "Service must be ClusterIP:8931"

d=$(yq 'select(.kind == "Deployment")' <<<"$out"); p=$(yq '.spec.template.spec' <<<"$d")
want "$d" '.spec.replicas == 1 and .spec.strategy.type == "Recreate"' "one replica, Recreate"
# terraform/network-policies.tf selects the pod by this label.
want "$d" '.spec.template.metadata.labels["app.kubernetes.io/instance"] == "app-playwright-mcp"' "pod label the NetworkPolicy selects"
want "$p" '.serviceAccountName == "app-playwright-mcp" and .automountServiceAccountToken == false and .enableServiceLinks == false' "own ServiceAccount, no token, no service links"
want "$p" '.securityContext | ((.runAsNonRoot == true) and (.runAsUser == 1000) and (.runAsGroup == 1000) and (.seccompProfile.type == "RuntimeDefault"))' "pod securityContext"
want "$p" '((.containers | length) == 1) and (((.initContainers // []) | length) == 0)' "one container"
want "$p" '.containers[0].securityContext | ((.readOnlyRootFilesystem == true) and (.allowPrivilegeEscalation == false) and ((.capabilities.drop | join(",")) == "ALL") and (.privileged != true) and (.capabilities.add == null))' "container securityContext"
want "$p" '.containers[0].image | test("^mcr\.microsoft\.com/playwright/mcp:v[0-9.]+@sha256:[0-9a-f]{64}$")' "image pinned by tag and digest"
[[ $(yq '[.. | select(tag == "!!map") | select(has("secretKeyRef") or has("configMapKeyRef") or has("secretRef") or has("configMapRef") or has("secret") or has("configMap") or has("projected") or has("hostPath") or has("persistentVolumeClaim"))] | length' <<<"$p") == 0 ]] || fail "no Secret, ConfigMap, hostPath or PVC (add a Reloader annotation with the first Secret or ConfigMap)"
[[ $(yq '[.volumes[] | select(.emptyDir.sizeLimit)] | length' <<<"$p") == 2 && $(yq '[.containers[0].volumeMounts[].mountPath] | sort | join(",")' <<<"$p") == /home/node,/tmp ]] || fail "two size-limited emptyDirs at /home/node and /tmp"
want "$p" '[.containers[0] | (.startupProbe, .readinessProbe, .livenessProbe) | select(.tcpSocket.port == 8931)] | length == 3' "three TCP probes on 8931"
want "$p" '.containers[0].resources | ((.requests.memory != null) and (.limits.memory != null))' "memory request and limit"

args=$(yq -r '.containers[0].args[]' <<<"$p")
# LiteLLM sends the URL's host:port as Host and the server compares the whole header.
url=$(yq -r '.proxy_config.mcp_servers.playwright_mcp.url' argocd/apps/litellm/values-k3d.yaml)
[[ $url =~ ^http://([^/]+)/mcp$ ]] || fail "unexpected LiteLLM URL: $url"
expected="--allowed-hosts=${BASH_REMATCH[1]} --host=0.0.0.0 --isolated --output-max-size=10485760 --port=8931 --timeout-navigation=45000"
[[ $(sort <<<"$args" | paste -sd' ' -) == "$expected" ]] || fail "args: got '$(sort <<<"$args" | paste -sd' ' -)', want '$expected'"
echo "check-playwright-mcp: ok"
```

- [ ] **Step 2: Run** `mise exec -- bash scripts/check-playwright-mcp.sh`.
  Expect FAIL: `base row: off, platform-apps, no namespace creation`.
- [ ] **Step 3: Create `argocd/apps/playwright-mcp/values.yaml`:**

```yaml
# Playwright MCP (ADR-058) on app-template. ClusterIP only, no inbound auth: the
# LiteLLM key is the gate for agents, and any pod in the cluster can call it
# directly. No Secret or ConfigMap, so no Reloader annotation. The image tag and
# digest are bumped by hand (Renovate does not read this file).
defaultPodOptions:
  automountServiceAccountToken: false
  enableServiceLinks: false
  securityContext:
    runAsNonRoot: true
    runAsUser: 1000
    runAsGroup: 1000
    seccompProfile:
      type: RuntimeDefault

serviceAccount:
  app-playwright-mcp: {}

controllers:
  main:
    forceRename: app-playwright-mcp
    strategy: Recreate
    replicas: 1  # sessions live in the process
    containers:
      main:
        image:
          repository: mcr.microsoft.com/playwright/mcp
          tag: "v0.0.88@sha256:e2b408bd18452f9fcdbdda0d00c8377c430aaa6525cdc647e06557e4ec240fd3"
        # Added to the image entrypoint. --allowed-hosts compares the whole Host
        # header, port included. Navigation times out before LiteLLM's 60 s.
        # --output-max-size is per session (10 MiB); the volume limit bounds the pod.
        args:
          - --isolated
          - --port=8931
          - --host=0.0.0.0
          - --allowed-hosts=app-playwright-mcp.platform-apps.svc.cluster.local:8931
          - --timeout-navigation=45000
          - --output-max-size=10485760
        securityContext:
          readOnlyRootFilesystem: true
          allowPrivilegeEscalation: false
          capabilities:
            drop: [ALL]
        # TCP only: the server has no health endpoint. Proves it listens, not
        # that Chromium starts.
        probes:
          startup:
            enabled: true
            custom: true
            spec:
              tcpSocket: {port: 8931}
              periodSeconds: 5
              failureThreshold: 30
          readiness:
            enabled: true
            custom: true
            spec:
              tcpSocket: {port: 8931}
              periodSeconds: 10
          liveness:
            enabled: true
            custom: true
            spec:
              tcpSocket: {port: 8931}
              periodSeconds: 10
              failureThreshold: 6
        # Sized for two heavy pages at once (ADR-058 T8). All sessions share it.
        resources:
          requests: {cpu: 100m, memory: 256Mi}
          limits: {cpu: "2", memory: 2Gi}

service:
  main:
    controller: main
    type: ClusterIP
    ports:
      http:
        port: 8931

# No /dev/shm volume: Playwright starts Chromium with --disable-dev-shm-usage,
# so its shared memory goes to /tmp.
persistence:
  home:
    type: emptyDir
    sizeLimit: 1Gi
    globalMounts:
      - path: /home/node
  tmp:
    type: emptyDir
    sizeLimit: 1Gi
    globalMounts:
      - path: /tmp
```

- [ ] **Step 4: Create `argocd/apps/litellm/values-k3d.yaml`:**

```yaml
# k3d only (ADR-058): the Playwright MCP upstream lives next to the row that
# enables the browser (features.k3d.yaml app-playwright-mcp), so a cluster
# without the browser gets no dead upstream. Helm merges this map with values.yaml.
proxy_config:
  mcp_servers:
    playwright_mcp:
      url: "http://app-playwright-mcp.platform-apps.svc.cluster.local:8931/mcp"
      transport: http
      auth_type: none
      allow_all_keys: true
      # Remote code execution in the browser server process. A gateway filter,
      # not authorization: any pod can still call the Service directly.
      disallowed_tools:
        - browser_run_code_unsafe
```

- [ ] **Step 5: Add the base row** to `features.yaml`, after `app-litellm`:

```yaml
# Playwright MCP (ADR-058): browser for agents, ClusterIP only, reached through
# LiteLLM /mcp. No Terraform flag, Ingress, Secret or Homepage tile. Disabling
# the row leaves the pod running (preserveResourcesOnDeletion): delete by hand.
- name: app-playwright-mcp
  enabled: "false"
  autoSync: "true"
  sourceKind: helm
  chartRepo: https://bjw-s-labs.github.io/helm-charts
  chart: app-template
  chartVersion: "4.6.2"
  valuesPath: argocd/apps/playwright-mcp
  valueFile: values.yaml
  namespace: platform-apps
  createNamespace: "false"
  wave: "10"
```

- [ ] **Step 6: k3d overlay.** In `features.k3d.yaml` give `app-litellm`
  `valueFiles: [values-k3d.yaml]` (block style, as its neighbours) and append
  `app-playwright-mcp` with `enabled: "true"`.
- [ ] **Step 7: Run** `mise exec -- bash scripts/check-features-overlays.sh --against origin/master`.
  Expect FAIL: `k3d extras … got: ["app-playwright-mcp"]`.
- [ ] **Step 8: Allowlist**, k3d only:

```bash
sed -i '/^\["app-verdaccio", "app-onetimesecret-database", "app-vaultwarden-database"/s/"app-litellm", /"app-litellm", "app-playwright-mcp", /; /select(.name != "app-verdaccio" and .name != "app-onetimesecret-database"/s/ and .name != "app-litellm" / and .name != "app-litellm" and .name != "app-playwright-mcp" /' scripts/check-features-overlays.sh
git diff --stat scripts/check-features-overlays.sh   # 3 insertions, 3 deletions
```

  If the diff also touches a `prod` list, undo that line.
- [ ] **Step 9: Run**, all must pass:

```bash
mise exec -- bash scripts/check-playwright-mcp.sh          # check-playwright-mcp: ok
mise exec -- bash scripts/check-features-overlays.sh --against origin/master   # ok
mise exec -- kustomize build argocd/profiles/k3d >/dev/null && mise exec -- kustomize build argocd/bootstrap >/dev/null
```

- [ ] **Step 10: Prove the check can fail.** Change the port in the LiteLLM URL
  to 8932, run the check, expect `args: got …`, and restore the file.
- [ ] **Step 11: Commit** `feat(playwright-mcp): add browser MCP behind LiteLLM on k3d (ADR-058)`.

### Task 2: LiteLLM overlay check, both checks in CI

**Files:** `scripts/check-litellm.sh`, `.github/workflows/helm-charts.yaml`

**Consumes:** `argocd/apps/litellm/values-k3d.yaml` (Task 1).

- [ ] **Step 1: Add the second render** before the `kubeconform` block. The base
  assertions stay, four `mcp_servers` keys included:

```bash
# ADR-058: the k3d overlay adds playwright_mcp and keeps the four base servers.
k3d=$work/k3d.yaml
helm template app-litellm oci://ghcr.io/berriai/litellm-helm --version "$version" -n platform-apps --skip-tests \
  -f "$values" -f argocd/apps/litellm/values-k3d.yaml >"$k3d" 2>"$work/err" \
  || { cat "$work/err" >&2; fail "helm template values-k3d.yaml"; exit 1; }
k3dcfg=$work/config-k3d.yaml
yq 'select(.kind == "ConfigMap" and .metadata.name == "litellm-config") | .data["config.yaml"]' "$k3d" >"$k3dcfg"
is "k3d config.yaml mcp_servers" "$(yq '.mcp_servers | keys | join(",")' "$k3dcfg" | sorted)" "argocd_mcp,cloudflare_mcp,openrouter_mcp,playwright_mcp,tailscale_mcp"
is "k3d playwright_mcp url" "$(yq '.mcp_servers.playwright_mcp.url' "$k3dcfg")" "http://app-playwright-mcp.platform-apps.svc.cluster.local:8931/mcp"
is "k3d playwright_mcp transport/auth" "$(yq '.mcp_servers.playwright_mcp | [.transport, .auth_type, .allow_all_keys] | join(",")' "$k3dcfg")" "http,none,true"
is "k3d playwright_mcp disallowed_tools" "$(yq '.mcp_servers.playwright_mcp.disallowed_tools | join(",")' "$k3dcfg")" "browser_run_code_unsafe"
```

- [ ] **Step 2: Prove it can fail.** Delete `disallowed_tools` from the overlay,
  run `mise exec -- bash scripts/check-litellm.sh`, expect
  `FAIL: k3d playwright_mcp disallowed_tools` and exit 1, then restore it. Run
  again: every line `ok`, exit 0.
- [ ] **Step 3: CI.** In `helm-charts.yaml` add `scripts/check-litellm.sh` and
  `scripts/check-playwright-mcp.sh` to **both** `paths` lists, and after
  `./scripts/check-plex.sh` add both calls:

```yaml
          ./scripts/check-litellm.sh
          ./scripts/check-playwright-mcp.sh
```

- [ ] **Step 4: Run** `mise exec -- bash scripts/check-fork-safe-workflows.sh`;
  `grep -c 'check-playwright-mcp.sh' .github/workflows/helm-charts.yaml` gives 3.
- [ ] **Step 5: Commit** `ci(litellm): check the k3d MCP overlay and the browser app (ADR-058)`.

### Task 3: NetworkPolicy allow rule

**Files:** `terraform/network-policies.tf`,
`terraform/tests/network_policies.tftest.hcl`

**Consumes:** the pod label from Task 1.
**Proves:** the native half of T10. Decision 8.

- [ ] **Step 1: Write the failing test.** Copy the `mock_provider`,
  `override_module` and `variables` blocks from `plex.tftest.hcl` (everything
  before its first `run`), then add:

```hcl
run "no_policy_by_default" {
  command = plan

  assert {
    condition     = length(kubernetes_network_policy_v1.playwright_mcp_allow_ingress) == 0
    error_message = "default flag must create no policy"
  }
}

run "litellm_only_when_enabled" {
  command = plan

  variables {
    network_policies_enabled = true
  }

  assert {
    condition     = kubernetes_network_policy_v1.playwright_mcp_allow_ingress[0].spec[0].pod_selector[0].match_labels["app.kubernetes.io/instance"] == "app-playwright-mcp"
    error_message = "must select the browser pod"
  }
  assert {
    condition = (
      length(kubernetes_network_policy_v1.playwright_mcp_allow_ingress[0].spec[0].ingress) == 1 &&
      length(kubernetes_network_policy_v1.playwright_mcp_allow_ingress[0].spec[0].ingress[0].from) == 1 &&
      kubernetes_network_policy_v1.playwright_mcp_allow_ingress[0].spec[0].ingress[0].from[0].pod_selector[0].match_labels["app.kubernetes.io/instance"] == "app-litellm" &&
      kubernetes_network_policy_v1.playwright_mcp_allow_ingress[0].spec[0].ingress[0].from[0].pod_selector[0].match_labels["app.kubernetes.io/name"] == "litellm" &&
      length(kubernetes_network_policy_v1.playwright_mcp_allow_ingress[0].spec[0].ingress[0].from[0].namespace_selector) == 0
    )
    error_message = "must admit only LiteLLM pods of the same namespace"
  }
  assert {
    condition     = tostring(kubernetes_network_policy_v1.playwright_mcp_allow_ingress[0].spec[0].ingress[0].ports[0].port) == "8931"
    error_message = "must admit TCP 8931 only"
  }
}
```

- [ ] **Step 2: Run it**, expect FAIL (undeclared resource). `init` here is test
  setup only, as in `scripts/test-terraform-native.sh`:

```bash
(cd terraform && mise exec -- terraform init -backend=false -input=false >/dev/null &&
  mise exec -- terraform test -no-color -filter=tests/network_policies.tftest.hcl)
```

- [ ] **Step 3: Add the resource** after `litellm_allow_ingress`:

```hcl
# Playwright MCP (ADR-058) has no inbound auth and no Tailscale Ingress; LiteLLM in
# this namespace is its only intended client. No app flag in the count: the app has
# no Terraform flag. Labels of chart app-template 4.6.2 (release = Argo app name).
resource "kubernetes_network_policy_v1" "playwright_mcp_allow_ingress" {
  count = var.network_policies_enabled ? 1 : 0

  metadata {
    name      = "playwright-mcp-allow-ingress"
    namespace = kubernetes_namespace_v1.platform_apps.metadata[0].name
  }

  spec {
    pod_selector {
      match_labels = {
        "app.kubernetes.io/instance" = "app-playwright-mcp"
      }
    }
    policy_types = ["Ingress"]

    ingress {
      from {
        pod_selector {
          match_labels = {
            "app.kubernetes.io/instance" = "app-litellm"
            "app.kubernetes.io/name"     = "litellm"
          }
        }
      }
      ports {
        protocol = "TCP"
        port     = 8931
      }
    }
  }
}
```

- [ ] **Step 4: Update the file header.** Replace "Per-app allow rules live here
  too and also need that app's flag (for example backstage_enabled)." with the
  same sentence plus: "Exception: playwright_mcp_allow_ingress, whose app has no
  Terraform flag (ADR-058)."
- [ ] **Step 5: Run** the test again (`2 passed, 0 failed`), then
  `mise exec -- terraform fmt -check -recursive terraform` and
  `mise exec -- bash scripts/check-terraform-module.sh`.
- [ ] **Step 6: `terraform-skill` review**, at least twice, fixing findings
  between runs, until a run reports nothing new (coder pipeline, step 4).
- [ ] **Step 7: Commit** `feat(terraform): allow LiteLLM to reach Playwright MCP under NetworkPolicy`.

### Task 4: ADR amendment and docs

**Files:** `docs/decisions/ADR-058-playwright-mcp.md`, `TODO.md`,
`.agents/skills/setup-cluster/apps.md`, `.agents/skills/adding-an-app/SKILL.md`

- [ ] **Step 1: Add `## Amendment (2026-12-30): what the prototype found`** at the
  end of the ADR. The status line does not change. Content, with reasons from the
  spec's R table:
  - **A1 (Consequences).** Actions return a link to a file in the pod. Agents call
    `browser_snapshot` to read a page. No flag changes this in v0.0.88.
  - **A2 (decision 4).** `--output-max-size=10485760` is added. It is per session;
    directories outlive their session, and explicitly named files are not
    evicted. A full volume evicts the pod, with the consequences of a restart.
  - **A3 (decisions 4 and 7, T2, T8).** No `/dev/shm` volume; two `emptyDir`
    volumes, not three. T2 checks that `/dev/shm` is not a pod volume. T8 sets no
    `/dev/shm` size.
  - **A4 (decision 4).** Requests `100m`/`256Mi`, limits `2`/`2Gi`, with the T8
    numbers. Task 8 updates them.
  - **A5 (F5, T5).** After the idle close, the same MCP session gets a new blank
    page with no error.
  - **A6 (T13).** The test pauses the application controller, because the
    ApplicationSet restores a paused auto-sync.
- [ ] **Step 2: Mark the changed places** in the body with
  "(Amendment 2026-12-30)", as ADR-056 does: decisions 4 and 7, T2, T8, T13.
- [ ] **Step 3: `TODO.md`**, after the LiteLLM row:

```markdown
- [ ] Deploy Playwright MCP ([ADR-058](docs/decisions/ADR-058-playwright-mcp.md)): k3d first, prod off until the owner enables it ([rollout](docs/rollouts/ADR-058-playwright-mcp.md)). Follow-ups: per-key MCP scoping, egress policy with an enforcing CNI, LiteLLM release with `_start_relays`
```

- [ ] **Step 4: `apps.md`.** In the LiteLLM row, Argo CD rows become
  `app-litellm`, `app-litellm-database`, `app-playwright-mcp`.
- [ ] **Step 5: `adding-an-app`**, end of the "Terraform side" bullet: "An app with
  no Terraform flag gates its NetworkPolicy on `network_policies_enabled` alone
  (`playwright_mcp_allow_ingress`, ADR-058)."
- [ ] **Step 6: Walk** `docs/agents/shared-namespaces.md` line by line against the
  render and keep the result for the PR description.
- [ ] **Step 7: Commit** `docs(adr): record ADR-058 prototype findings and touchpoints`.

### Task 5: Static sweep and draft PR

- [ ] **Step 1: Run every check** (`testing-app-changes` step 1). Expect one
  failure, `test-terraform-native.sh` in `forgejo_s3.tftest.hcl`. Confirm that
  the same file fails on `origin/master`; anything else is yours to fix.
- [ ] **Step 2: Run** `ponytail-review` on `git diff origin/master...HEAD` and fix
  every Must-fix.
- [ ] **Step 3: Run** `mise exec -- npm ci` (a fresh worktree has no
  `node_modules`), then `mise exec -- npx commitlint --from origin/master --to HEAD`.
- [ ] **Step 4: Push the clean head** to `origin`, then to `github`. The sandbox
  reads the mirror and CI runs there. Wait for the mirror runs `Helm charts`,
  `Homepage checks`, `Terraform module`, `Secrets checks` and
  `Conventional commits`.
- [ ] **Step 5: Open a draft PR on Forgejo** titled
  `feat(playwright-mcp): run Playwright MCP behind the LiteLLM gateway (ADR-058)`.
  The body lists amendments A1–A6 (A2, A3 and A6 change ADR text), the checklist
  result, links to the mirror runs, and "Rollout plan: pending, Task 10".

### Task 6: Sandbox preflight and baseline

**Produces:** `$B` (scratch directory), root on the branch, no shims, `mcp.py`.

Follow `testing-app-changes` steps 2–5. This task lists only what is specific.

- [ ] **Step 1: Lease.** `devpod-lease.sh status --repo <owner/name>`. The
  prototype session holds 103. If it is not finished, stop and ask the coordinator
  to hand it over. Do not use `--force` on an active lease.
- [ ] **Step 2: Environment on 103:** `ENV` and `TF_VAR_env` are
  `homelab-sandbox-103`; `SOPS_AGE_KEY_FILE=$PWD/examples/complete/secrets/age.key`.
  Check that `kubectl -n argocd get applicationset homelab -o jsonpath='{.status.conditions}'`
  shows no error.
- [ ] **Step 3: Write `$B/mcp.py`** (standard library only; not committed). It runs
  inside the LiteLLM container, so the key never leaves the pod:
  `kubectl -n platform-apps exec -i deploy/litellm -c litellm -- python3 - < file`.
  - `Session(url, key=None, host=None)` sends `initialize` and
    `notifications/initialized`, and keeps `Mcp-Session-Id`.
  - `.list() -> (names, seconds)`, `.tool(name, **args) -> (text, seconds)`,
    `.status` is the HTTP status of `initialize`.
  - Gateway: `http://localhost:4000/mcp` with the key from
    `os.environ["LITELLM_MASTER_KEY"]`. Direct: the Service URL, no key.
- [ ] **Step 4: Return root to `master`** through the override file, plan (root
  only), apply. The prototype's browser objects stay behind
  (`preserveResourcesOnDeletion`): when its Application is gone, delete
  Deployment, Service and ServiceAccount `app-playwright-mcp`. This is a first
  run of T11.
- [ ] **Step 5: Replace the shims** (spec, "Sandbox"):

```bash
kubectl -n platform-apps get cm,secret -l adr058-shim=true -o name   # exactly the two shims
kubectl -n platform-apps delete cm,secret -l adr058-shim=true
```

  Check the certificate budget first ([tailscale-certificates.md](../../agents/tailscale-certificates.md)),
  read why `litellm_override.tf` sets the flag, then remove
  `litellm_enabled = false` and plan. Expect ConfigMap `litellm-public`, Ingress
  `litellm` and the root change. **Stop** on any destroy or replace, or if the
  budget is short (then use the spec's fallback). Apply, and wait until the
  operator has written `litellm-oidc` and LiteLLM is `3/3`.
- [ ] **Step 6: Gate G1.** On `master`, record `tools/list` (five runs, median and
  maximum) and one read-only call per upstream. `argocd_mcp` and `tailscale_mcp`
  must answer. Record the `openrouter_mcp` and `cloudflare_mcp` errors as
  pre-existing drift; do not ask for credentials (owner waiver).
- [ ] **Step 7: Baseline** `apps.txt` and `hosts.txt`, then point root at
  `t3/adr-058-playwright-impl`, plan (`1 to change`), apply.

### Task 7: Live proof T2–T7, T9, T12

- [ ] **T2.** `app-playwright-mcp` is Synced/Healthy on the branch head. Ten
  minutes after Ready: 0 restarts. `.spec.template.spec.volumes` has `home` and
  `tmp` only.
- [ ] **T3.** Direct `Session` on the Service DNS name: 200. On
  `http://app-playwright-mcp:8931/mcp`: 403.
- [ ] **T4 (gate).** Gateway `list()`: 24 names start with
  `playwright_mcp-browser_`, none contains `browser_run_code_unsafe`, and
  `argocd_mcp` and `tailscale_mcp` list what they listed in G1. Calling
  `playwright_mcp-browser_run_code_unsafe` is refused. Without a key: 401. Five
  timed runs beside the G1 numbers. If a client times out, **stop**: the three
  choices in the ADR go to the owner.
- [ ] **T5, first half.** One session: navigate to `https://example.com`, then
  `browser_snapshot` contains `Example Domain`. A 200 through LiteLLM proves the
  `Host` header, because the server compares all of it. A second session shows
  `about:blank`. Then one real agent client: port-forward LiteLLM, put a scoped key
  in an environment variable, and start `claude` with a temporary `--mcp-config`
  that points at it. Ask it to open a page and quote the heading. Record whether
  it kept its session and whether it called `browser_snapshot` by itself.
- [ ] **T6.** Delete the pod during a session. Record the old session's error; a
  new session navigates.
- [ ] **T7.** In the LiteLLM container start a TCP listener that accepts and never
  answers, on the pod IP. Navigate to it: an error that names the URL at about
  45 s. The next navigation works. Stop the listener.
- [ ] **T9.** `kubectl get ingress -A` and the tailnet device list show nothing
  for the app; the Service is `ClusterIP`. A direct session with no key lists 25
  tools, `browser_run_code_unsafe` included. `check-playwright-mcp.sh` and the
  base render in `check-litellm.sh` cover the prod half.
- [ ] **T12.** Through LiteLLM open Mailpit, `https://kubernetes.default.svc`, a
  node address and one LAN address. Record loaded, refused or certificate error.
  Write "LAN host", not the address. Do not copy page content: Mailpit shows
  login codes.

### Task 8: Memory, idle and output growth (T8, T5 second half)

Working set is `memory.current` minus `inactive_file` from
`/sys/fs/cgroup/memory.stat`, read with `kubectl exec` in the browser pod.

- [ ] **Step 1: Restart the pod** and record: idle; one simple session; three
  simple; one heavy page; **two heavy pages in two sessions**; everything closed.
  Use one named public page as "heavy" and write its URL in the evidence.
- [ ] **Step 2: One background run of about 70 minutes** covers both waits. Open
  five sessions with a page each and do not send `DELETE`; in one, record a
  snapshot. Sample the working set every 5 minutes. After 65 minutes call
  `browser_snapshot` in that session. Record the result (`about:blank` or an
  error), whether a new session works, restarts, and whether memory fell.
- [ ] **Step 3: Output growth.** `du -sb /home/node` and the file count before and
  after Tasks 7 and 8; compute bytes per action and how many actions fill 1 GiB.
  If that is fewer than 5000, switch to `--snapshot-mode=none` (R2): update the
  args in the values and the check, and amendment A2.
- [ ] **Step 4: Apply the sizing rule** in the spec. If the limit changes, update
  the values and A4 and repeat T2.
- [ ] **Step 5: Commit** `docs(adr): record ADR-058 memory measurements`, or
  `fix(playwright-mcp): size memory from the T8 measurement` if a value changed.

### Task 9: Failure, NetworkPolicy and rollback (T13, T10, T11)

- [ ] **T13 (gate).** Pause the controller, because the ApplicationSet would undo a
  paused auto-sync:

```bash
kubectl -n argocd scale statefulset/argocd-application-controller --replicas=0
kubectl -n platform-apps scale deploy/app-playwright-mcp --replicas=0
```

  Record `tools/list` time and one read-only call each on `argocd_mcp` and
  `tailscale_mcp`. If those calls miss the client timeout, restore and **stop**: the
  same three choices go to the owner. Then restart LiteLLM with the browser still
  down and record the time to Ready. Scale the browser to 1 and record whether
  its tools appear without another LiteLLM restart. **Always restore the
  controller to 1**, also after a failure, and wait for Synced.
- [ ] **T10.** From a detached worktree of the branch, against the live state and
  without applying: the default flag plans no NetworkPolicy; with
  `TF_VAR_network_policies_enabled=true` the plan contains
  `playwright_mcp_allow_ingress`. Link the gitignored inputs from the state
  checkout. Delete the plan files and the worktree.
- [ ] **T11.** On a temporary branch `t3/adr-058-rollback-test`, pushed to
  `github`: commit 1 removes `valueFiles` from `app-litellm`; commit 2 disables
  the row. Point root at it. After commit 1, LiteLLM restarts and lists
  what it listed in G1. After commit 2, wait until the Application is gone, then:

```bash
kubectl -n platform-apps delete deployment,service,serviceaccount app-playwright-mcp
kubectl -n platform-apps get all,sa -l app.kubernetes.io/instance=app-playwright-mcp   # nothing
```

  Point root back at the implementation branch, wait for Healthy, and only then
  delete the temporary branch.
- [ ] **Evidence.** Compare `apps.txt` and `hosts.txt` with the baseline; the only
  new host is LiteLLM's. Post the `testing-app-changes` comment with the head
  SHA, a row per test and pre-existing drift. Under "Not verified" put `tools/list`
  time with four working upstreams, "waived by owner".

### Task 10: Rollout plan

**Files:** `docs/rollouts/ADR-058-playwright-mcp.md`. Base it on the final code and
the measured numbers. Shape: [ADR-057 rollout](../../rollouts/ADR-057-plex-media-server.md).

- [ ] **Step 1: Scope.** ADR and PR links; starting point: a release with ADR-040,
  `argocd_app_enable_overrides` (ADR-038) and LiteLLM (ADR-047); target `<TAG>`,
  pending until published; no breaking change; an upgrade alone changes nothing;
  enabling restarts LiteLLM once and ends open gateway sessions.
- [ ] **Step 2: Prerequisites.** LiteLLM Healthy; an overlay repository; a node with
  2 GiB to spare and about 1.6 GB of disk for the image; the owner has read the T8
  and T12 results; every holder of a LiteLLM key may use the browser. No backup is
  needed: there is no data.
- [ ] **Step 3: Upgrade**, from `<CONSUMER_ROOT>`:
  1. Bump the module and `argocd_code_revision` to `<TAG>`; plan; only the root
     revision changes for this ADR.
  2. Add `"app-playwright-mcp"` to `argocd_app_enable_overrides`; plan, apply; wait
     for `rollout status deploy/app-playwright-mcp`.
  3. Put the `proxy_config.mcp_servers.playwright_mcp` block from
     `values-k3d.yaml` into `<argocd_overlay_path>/app-litellm.yaml`, and
     `"app-litellm"` into `argocd_overlay_apps`; plan, apply; wait for LiteLLM.
  A cluster on the k3d profile gets both halves with step 1.
- [ ] **Step 4: Verification.** Per stage, with a stop condition: Ready with 0
  restarts; 24 tools and no `browser_run_code_unsafe`; 401 without a key; navigate
  then `browser_snapshot`; the other upstreams answer within the client's timeout;
  no Ingress. Separate what the sandbox proved from what it did not (enforced
  PodSecurity `baseline`, an enforcing CNI, the consumer's own LAN, and
  `tools/list` time with all four other upstreams working). State the
  agent rules: keep `Mcp-Session-Id`, call `browser_snapshot`, reconnect after a
  restart.
- [ ] **Step 5: Recovery.** Decision 11 as three ordered steps with the commands
  from T11, and why the third is required. Nothing is irreversible. If
  `tools/list` times out, removing the LiteLLM entry is the first action.
- [ ] **Step 6: PR description.** Add a **Rollout plan** section that links the file
  and summarizes the consumer actions. Put prod enablement under its own heading
  with the T8 numbers and the T12 list.
- [ ] **Step 7: Commit** `docs(rollout): add ADR-058 upgrade and rollback plan`
  with no skip marker, because it is the head. Repeat Task 5 steps 1–4. If only
  docs changed since the sandbox run, say so beside the evidence SHA.
- [ ] **Step 8: Mark the PR ready** when the mirror's checks are green, T4 and T13
  passed within the owner waiver, and the rollout file and PR section
  exist. Otherwise it stays a draft.

## After merge (`testing-app-changes` step 8)

1. Point every override on 103 back at `master`; plan (root only); apply;
   root is Synced/Healthy.
2. Keep the LiteLLM Ingress (ADR-047 D15). Check that nothing carries
   `adr058-shim=true`.
3. Release the 103 lease. The owner decides when to delete the prototype branch.
