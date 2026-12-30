# ADR-058 rollout — Playwright MCP behind the LiteLLM gateway

- ADR: [ADR-058](../decisions/ADR-058-playwright-mcp.md) (Accepted)
- Implementation PR: [PR #20](https://forgejo.tailc64409.ts.net/vymarkov/homelab/pulls/20)
- Target release: pending until a tag is published.

## Scope

A new optional app, `app-playwright-mcp`, and one new LiteLLM upstream. **Off in
the base and in the prod profile.** No breaking change and no data. An upgrade
alone changes nothing on a cluster that does not use the k3d profile.

- **Starting point:** a module release with `argocd_app_enable_overrides`
  (ADR-038), consumer overlay values (ADR-040) and LiteLLM (ADR-047).
- **Target:** module revision `<TAG>` (the release that contains this PR).
- **Affected:** three objects named `app-playwright-mcp` in `platform-apps`
  (Deployment, Service, ServiceAccount) and the LiteLLM configuration.
- **Downtime:** adding or removing the upstream restarts LiteLLM once. Open
  gateway sessions end, and agents reconnect.
- **k3d profile:** both halves are on, so step 1 below enables everything in one
  sync.

## Prerequisites

- LiteLLM is Synced and Healthy, and runs a **stable** release whose
  `subscriptions.py` lists only the relay's own upstream. As of 2026-12-30 only
  `v1.117.0-rc.1` does. This is an owner decision for prod
  ([amendment A7](../decisions/ADR-058-playwright-mcp.md#amendment-2026-12-30-what-the-prototype-found)).
  On an older release each new agent session sends about 12 requests to
  `tailscale_mcp`, which allows 120 a minute.
- An overlay repository (`argocd_overlay_repo_url`).
- A node with 2 GiB of memory to spare and about 1.6 GB of disk for the image.
- The owner has read two results on the PR: the memory table (T8) and the list of
  what the browser can reach (T12).
- You accept two things. Every holder of a LiteLLM key can use the browser, also
  with a key limited to other MCP servers. Any pod in the cluster can call the
  Service directly, with no key.

No backup is needed.

Placeholders: `<CONSUMER_ROOT>` (your Terraform root module), `<TAG>`,
`<argocd_overlay_path>`.

## Upgrade

Run Terraform from `<CONSUMER_ROOT>`, never from this repository's `terraform/`.
The browser goes first: the reverse order points LiteLLM at a Service that is
still pulling its image.

1. Bump the module `source` ref and `argocd_code_revision` to `<TAG>`.

   ```bash
   terraform init -upgrade
   terraform plan -out=bump.plan   # for this ADR: only argocd_root changes
   terraform apply bump.plan
   ```

   With `network_policies_enabled = true` the plan also adds
   `kubernetes_network_policy_v1.playwright_mcp_allow_ingress`.

2. Add `"app-playwright-mcp"` to `argocd_app_enable_overrides`, then plan and
   apply. Only `argocd_root` changes. Argo CD needs a minute to create the
   Application; go on when it is Synced and Healthy.

   ```bash
   kubectl -n argocd get application app-playwright-mcp
   kubectl -n platform-apps rollout status deploy/app-playwright-mcp --timeout=10m
   ```

3. Add this block to `<argocd_overlay_path>/app-litellm.yaml` in the overlay
   repository. It is the block in
   [`values-k3d.yaml`](../../argocd/apps/litellm/values-k3d.yaml).

   ```yaml
   proxy_config:
     mcp_servers:
       playwright_mcp:
         url: "http://app-playwright-mcp.platform-apps.svc.cluster.local:8931/mcp"
         transport: http
         auth_type: none
         allow_all_keys: true
         disallowed_tools:
           - browser_run_code_unsafe
   ```

   Add `"app-litellm"` to `argocd_overlay_apps` if it is not there yet, then plan
   and apply.

   ```bash
   kubectl -n platform-apps get configmap litellm-config -o yaml | grep playwright_mcp   # synced
   kubectl -n platform-apps rollout status deploy/litellm --timeout=10m
   ```

   When `app-litellm` is already in `argocd_overlay_apps`, the overlay commit is
   enough and the plan has no change.

## Verification

| Stage | Check | Stop when |
|---|---|---|
| Before step 3 | `kubectl -n platform-apps get pod -l app.kubernetes.io/instance=app-playwright-mcp` shows `1/1`; still 0 restarts after 10 minutes | it restarts |
| Before step 3 | `kubectl get ingress -A` shows nothing for the app; the Service is `ClusterIP` | it is reachable from outside the cluster |
| After step 3 | `tools/list` with a key: 24 tools start with `playwright_mcp-browser_`, and `browser_run_code_unsafe` is not among them | the unsafe tool is listed |
| After step 3 | The same request without a key is `401` | any other answer |
| After step 3 | The other upstreams list the tools they listed before, and one read-only call on each works | one is missing: recovery step 1 |
| After step 3 | In one session, `browser_navigate` to `https://example.com`, then `browser_snapshot` shows `Example Domain` | an error |
| First day | The LiteLLM log has no `answered 429 to tools/list` | it repeats: recovery step 1 |

Tell the people who run agents:

- Keep the `Mcp-Session-Id`. Without it every call gets a new blank page.
- Call `browser_snapshot` to read a page. `browser_navigate` returns only a link
  to a file in the pod.
- After a restart of the browser or LiteLLM, reconnect. The old session keeps
  failing.
- A page left alone can be gone. Navigate again.

**Proof so far.** The k3d evidence is on the PR. These points are not proven
there: PodSecurity `baseline` when it is enforced, a CNI that enforces
NetworkPolicy, your own LAN, and `tools/list` time with all four other upstreams
working (waived by the owner for k3d).

## Recovery

Nothing here is irreversible, and there is no data to restore. If `tools/list`
times out or other upstreams fail, do step 1 first. It is enough to bring the
gateway back.

1. Remove the `playwright_mcp` block from `<argocd_overlay_path>/app-litellm.yaml`.
   LiteLLM restarts once, and its tool list is as before. On the sandbox this took
   about 30 seconds.
2. Remove `"app-playwright-mcp"` from `argocd_app_enable_overrides`, then plan and
   apply. Wait until the Application is gone. While it exists, `selfHeal`
   recreates what you delete.

   ```bash
   kubectl -n argocd get application app-playwright-mcp   # NotFound
   ```

3. Delete the objects. Argo CD keeps them (`preserveResourcesOnDeletion`), so
   without this step a browser with no login keeps running.

   ```bash
   kubectl -n platform-apps delete deployment,service,serviceaccount app-playwright-mcp
   kubectl -n platform-apps get all,sa -l app.kubernetes.io/instance=app-playwright-mcp   # nothing
   ```

On the k3d profile, steps 1 and 2 are the `valueFiles` line of `app-litellm` and
the `app-playwright-mcp` row in `argocd/config/features.k3d.yaml`.
