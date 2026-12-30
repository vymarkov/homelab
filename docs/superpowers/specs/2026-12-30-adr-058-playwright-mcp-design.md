# ADR-058 implementation — design

Date: 2026-12-30. ADR-058 is Accepted (owner, 2026-12-30). This spec covers one
PR and a k3d sandbox proof: no merge and no production change.
Implements [ADR-058](../../decisions/ADR-058-playwright-mcp.md) decisions 1–12
and Test plan T1–T13.
Plan: [2026-12-30-adr-058-playwright-mcp.md](../plans/2026-12-30-adr-058-playwright-mcp.md).
Branch: `t3/adr-058-playwright-impl`.

## Intent

Agents that use the cluster's LiteLLM gateway get a browser. One Argo app runs
Microsoft Playwright MCP behind a ClusterIP Service; LiteLLM lists its tools at
`/mcp`. It is on for k3d and off everywhere else.

## Goals

- Argo row `app-playwright-mcp` (`app-template` 4.6.2), off in the base, on in
  `features.k3d.yaml`.
- LiteLLM upstream `playwright_mcp` in `argocd/apps/litellm/values-k3d.yaml`.
- `check-playwright-mcp.sh` and `check-litellm.sh` both run in CI.
- A NetworkPolicy allow rule, gated on `network_policies_enabled` alone.
- An ADR amendment for what the prototype found.
- Sandbox proof of T1–T13 and `docs/rollouts/ADR-058-playwright-mcp.md`.

## Non-goals

- `features.prod.yaml`, the prod allowlists, `homelab-infra`.
- Inbound authentication, egress policy, per-key MCP scoping, a LiteLLM upgrade.
- A Terraform flag, an `examples/` variable, an Ingress, a certificate, OIDC, a
  Homepage tile, a Secret, a ConfigMap, a PVC.
- `.cursor/mcp.json` and `docs/testing/ui-checks.md` (decision 12).
- Changing the ADR status.

## Findings since the ADR

Sources: the prototype on `homelab-sandbox-103` (branch
`t3/adr-058-playwright-prototype`, `26c464c4` and `4dd02f05`);
`playwright-core` `1.67.0-alpha-2026-12-17` `lib/coreBundle.js`, the version
v0.0.88 pins; and a local `docker run` of the pinned image (uid 1000, read-only
root, all capabilities dropped, 2 GiB limit). The local run touched no cluster.

| # | Found | Resolution |
| --- | --- | --- |
| R1 | `browser_navigate` and other actions return a link to a snapshot file in the pod, not the page. In `Response._build`, any snapshot that is not an explicit `browser_snapshot` call goes to a file, and no flag changes that. `file://` is blocked, so an agent cannot open the link. A follow-up action does return a short inline diff (up to 4000 characters). | Not configurable. **Amendment A1:** agents call `browser_snapshot` to see a page. |
| R2 | `--snapshot-mode=none` writes no snapshot files, but also removes the inline diff after an action. | Keep the default `full`, as on the workstation. `none` is the fallback if R3 becomes a problem. |
| R3 | Output eviction is off by default. `--output-max-size=<bytes>` turns it on, but the budget is **per session**: files go to `/home/node/.playwright-mcp/<client id>/`, and the check reads that directory only. The directory stays after `DELETE`. A file saved with an explicit `filename` goes to `/home/node` and is never evicted. | `--output-max-size=10485760` (10 MiB). It bounds one session, not the pod. The volume's `sizeLimit` bounds the pod: past 1 GiB the kubelet evicts it and the Deployment starts a new one. **Amendment A2.** |
| R4 | Playwright always starts Chromium with `--disable-dev-shm-usage`. In the local run `/dev/shm` stayed empty; Chromium's shared memory goes to `/tmp`. | Drop the `/dev/shm` volume. **Amendment A3.** The runtime's own 64 MiB `/dev/shm` remains. |
| R5 | T8 in the prototype: 64 MiB idle, 217 and 308 MiB with one and three simple sessions, 745 MiB with one heavy page, 412 MiB with five abandoned sessions. Two heavy pages project to about 1426 MiB, 93% of the prototype's 1536 MiB limit. | Limit `2Gi`, checked again by T8 with the rule under "Sizing". **Amendment A4.** |
| R6 | F5 left the idle case open. With `--idle-timeout=15000`, the next `browser_snapshot` in the same MCP session returned `about:blank` with no error, and navigation then worked. | The page is lost silently, but the Playwright session survives. **Amendment A5.** T5 still records what a client sees through LiteLLM. |
| R7 | T13 says to pause auto-sync on the app. [argocd.md](../../agents/argocd.md) says that does not stick: the ApplicationSet writes the policy back within a minute. | T13 pauses the application controller instead. **Amendment A6.** |
| R8 | On 103 `openrouter_mcp` answers 401 and `cloudflare_mcp` 403, without the browser involved. | Gate G1 below. |
| R9 | 103 has `litellm_enabled = false` in a local override, so the prototype created `cm/litellm-public` and `secret/litellm-oidc` by hand (label `adr058-shim=true`). | Replace them with the real objects before the proof (see "Sandbox"). |
| R10 | `test-terraform-native.sh` fails on `master` in `forgejo_s3.tftest.hcl` (Hermes precondition). | Not touched here. This PR's test file runs with `-filter`. |

The amendments go into the ADR as one section, "Amendment (2026-12-30)", with
the status line unchanged. A2, A3 and A6 change ADR text (decisions 4 and 7,
T2, T8, T13), so the PR description lists them for the owner's merge review.

## Final configuration

### Workload

`argocd/apps/playwright-mcp/values.yaml` renders exactly a ServiceAccount, a
Service and a Deployment, all named `app-playwright-mcp`.

| Item | Value |
| --- | --- |
| Image | `mcr.microsoft.com/playwright/mcp:v0.0.88@sha256:e2b408bd18452f9fcdbdda0d00c8377c430aaa6525cdc647e06557e4ec240fd3` |
| Args | `--isolated`, `--port=8931`, `--host=0.0.0.0`, `--allowed-hosts=app-playwright-mcp.platform-apps.svc.cluster.local:8931`, `--timeout-navigation=45000`, `--output-max-size=10485760` |
| Controller | `forceRename: app-playwright-mcp`, 1 replica, `Recreate` |
| Pod | uid and gid 1000, `runAsNonRoot`, seccomp `RuntimeDefault`, no ServiceAccount token, no service links |
| Container | read-only root filesystem, no privilege escalation, all capabilities dropped |
| Probes | `tcpSocket` 8931: startup 5 s × 30, readiness 10 s, liveness 10 s × 6 |
| Volumes | `emptyDir` 1 GiB at `/home/node`, `emptyDir` 1 GiB at `/tmp` |
| Resources | requests `100m` / `256Mi`, limits `2` CPU / `2Gi` |
| Service | ClusterIP, port 8931 |

### Sizing

- **Request 256Mi:** covers idle (64 MiB) and one simple session (217 MiB).
- **CPU limit 2:** the value the prototype measured with. CPU pressure slows the
  pod; it does not end sessions.
- **Limit 2Gi:** two heavy pages with about 30% to spare.
- **Rule for T8:** keep `2Gi` if two heavy sessions together stay at or below
  1638 MiB (80%). Otherwise raise it in 512 MiB steps to the first value that
  satisfies the rule, up to `3Gi`. If `3Gi` is not enough, keep `3Gi`, record the
  number, and put it first in the PR's prod-enablement notes.
- LiteLLM can hold 100 sessions per owner, so no limit makes an out-of-memory
  kill impossible. It ends every session (ADR Consequences).

### Argo rows

- `features.yaml`: decision 2 verbatim, after `app-litellm`.
- `features.k3d.yaml`: `app-playwright-mcp` on; `app-litellm` gets
  `valueFiles: [values-k3d.yaml]`.
- Both rows are wave 10, so k3d applies them in one sync. Decision 10's order
  (browser Ready first) is for a cluster that already serves agents. T13 records
  what LiteLLM does when it starts first.

### LiteLLM

`argocd/apps/litellm/values-k3d.yaml` is decision 6 verbatim. No
`static_headers.Host`: the prototype's calls through LiteLLM succeeded, and the
server answers 403 unless the whole `Host` header matches.

### Terraform

`kubernetes_network_policy_v1.playwright_mcp_allow_ingress` in
`terraform/network-policies.tf`, named `playwright-mcp-allow-ingress`:

- `count = var.network_policies_enabled ? 1 : 0`. The file's header comment gets
  this exception, because the app has no Terraform flag.
- Selects `app.kubernetes.io/instance: app-playwright-mcp`.
- Admits TCP 8931 from pods in the same namespace labelled
  `app.kubernetes.io/instance: app-litellm` and `app.kubernetes.io/name: litellm`.
- With the default flag the plan does not change.

## Trust boundaries

```text
agent ──HTTPS, LiteLLM key──► Tailscale Ingress ─► LiteLLM /mcp
                                                     │ HTTP, no auth
any pod ──HTTP, no key, all 25 tools──────────────►  Service app-playwright-mcp:8931
                                                     ▼
                                     node + one Chromium (no sandbox)
                                                     │ egress is open
                                 internet · ClusterIP services · nodes · LAN
```

- The key and `disallowed_tools` apply on the LiteLLM path only. A pod that calls
  the Service directly can run code in the browser process (accepted, decision 1).
- The Host allowlist stops DNS rebinding. It is not authentication: any pod can
  send the right header.
- What contains a compromised page is the pod: unprivileged, no token, no Secret,
  no persistent data. All sessions share it.
- T12 records what the browser can reach. Closing it needs a CNI that enforces
  egress policy.

## Session model

| Event | What the client sees |
| --- | --- |
| Same `Mcp-Session-Id` | Its page and login persist |
| No `Mcp-Session-Id` | A new blank page on every call |
| Second session | Isolated from the first |
| Gateway session idle 30 to 60 minutes | LiteLLM may drop it |
| Browser context idle 60 minutes | `about:blank`, no error (R6) |
| Pod restart, eviction or OOM kill | The old gateway session keeps failing; a new one works (F8) |

## Checks and CI

- `scripts/check-playwright-mcp.sh` (new) asserts the table above, that prod has
  no row, and that `--allowed-hosts` equals the host and port in the LiteLLM URL.
  The version in the plan passed on the intended values and rejected 14
  single-change breakages.
- `scripts/check-litellm.sh` gets a second render with `values-k3d.yaml`.
- Both join `.github/workflows/helm-charts.yaml`, in the steps and in both path
  filters.
- `scripts/check-features-overlays.sh`: the k3d allowlist and its two filters.
- `terraform/tests/network_policies.tftest.hcl` (new): no policy by default, and
  the exact selectors when the flag is on.

GitHub Actions run on pushes to the `github` mirror. Forgejo has no runner, so
the PR links the mirror's runs.

## Documentation

- ADR-058: the amendment section.
- `TODO.md`: a row beside the LiteLLM one.
- `.agents/skills/setup-cluster/apps.md`: `app-playwright-mcp` joins the LiteLLM
  row, so turning LiteLLM off also turns the browser off.
- `.agents/skills/adding-an-app/SKILL.md`: one line on the NetworkPolicy rule for
  an app with no Terraform flag.
- `docs/rollouts/ADR-058-playwright-mcp.md`: the consumer upgrade.

[Shared-namespace checklist](../../agents/shared-namespaces.md), all satisfied:
every object is named `app-playwright-mcp`; it references no Secret, ConfigMap or
other ServiceAccount; `createNamespace: "false"`; no Role, CRD or finalizer; no
app key starts with `app-playwright-mcp-`. The checklist itself needs no edit.

## Sandbox

**Workspace.** `homelab-sandbox-103`, whose lease the prototype session holds.
101 and 102 cannot generate apps (their Terraform predates `pocketIdClients`).
The work does not touch them.

**Shims.** The proof uses the objects a real cluster has:

1. Delete `cm/litellm-public` and `secret/litellm-oidc`, only if they carry
   `adr058-shim=true`.
2. Remove `litellm_enabled = false` from the local override and apply. Terraform
   creates the ConfigMap and the Ingress; the Pocket ID operator writes the Secret.
3. The Ingress costs one certificate. ADR-047 D15 already allows it on the k3d
   sandbox after a check of the certificate budget. If the budget is short, keep
   the override and the shims for the proof, say so in the evidence, and delete
   the shims afterwards. The shims never enter Git.

**Gate G1: upstream baseline.** T4 and T13 are about the other upstreams
answering in time, so they need a baseline from *before* the browser entry.

- Record `tools/list` and one read-only call per upstream on `master` first.
- `openrouter_mcp` (401) and `cloudflare_mcp` (403) are credential problems in
  Secret `litellm`, not a result of this change.
- **Owner waiver (2026-12-30):** T4 and T13 run on `argocd_mcp` and
  `tailscale_mcp` only. No new credentials are needed, and the two failing
  upstreams do not keep the PR a draft.
- The waiver covers coverage, not the result. A client timeout, or a failure of
  `argocd_mcp` or `tailscale_mcp`, still stops the work.
- Not proven, and stated in the evidence and the rollout plan: `tools/list` time
  with all four upstreams working. A cluster that has all four measures it when
  it enables the entry.
- **Result and owner decision (2026-12-30):** no client timed out, but the entry
  makes each new gateway session load `tailscale_mcp`, which then answers `429`
  under bursts (ADR amendment A7). Accepted on k3d; prod waits for a stable
  LiteLLM release with the fix.

## Test plan mapping

| Test | Proof | Prototype | Plan task |
| --- | --- | --- | --- |
| T1 | Check scripts | passed, without this script | 1, 2, 5 |
| T2 | Ready, 0 restarts after 10 min; `/dev/shm` is no longer the memory volume (A3) | passed | 7 |
| T3 | 200 on the Service DNS name, 403 on the short name | passed | 7 |
| T4 | 24 tools, 401 without a key, timing with and without the entry; **gate**, two upstreams (waiver) | partial (R8) | 6, 7 |
| T5 | Navigate and snapshot, one real agent client, more than 60 min idle | client and idle not run | 7, 8 |
| T6 | Pod deleted during a session | passed | 7 |
| T7 | Error at about 45 s, next navigation works | passed | 7 |
| T8 | Memory table, including after idle cleanup; output growth | cleanup not run | 8 |
| T9 | No Ingress or tailnet device; 25 tools without a key; prod has neither half | passed | 1, 7 |
| T10 | Two plans, not applied | not run | 9 |
| T11 | Rollback leaves nothing; `argocd_mcp` and `tailscale_mcp` still answer | not run | 9 |
| T12 | Reachability list | recorded | 7 |
| T13 | Browser down, and LiteLLM started first; **gate**, two upstreams (waiver) | partial (R8) | 9 |

Every test runs again on the final commit. Prototype results are input, not
evidence.

## Rollout

- **Module upgrade:** nothing changes for a consumer who leaves the row off.
- **Enabling:** the browser first, through `argocd_app_enable_overrides`; when its
  pod is Ready, the LiteLLM entry through the consumer's ADR-040 overlay. The
  second step restarts LiteLLM and ends open gateway sessions.
- **Rollback:** decision 11, in that order. The last step deletes the Deployment,
  Service and ServiceAccount by hand. No data or state is involved.
- **Before prod:** the owner needs the T8 numbers and the T12 list.
