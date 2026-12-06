# DR without Tailscale (local first)

**Date:** 2026-11-13  
**Status:** Approved  
**Scope:** `examples/disaster-recovery/` + minimal `terraform/` gating so Tailscale is not a hard dependency for the DR harness

## Goal

Run the full CNPG backup → recovery → `restore-check` path on local k3d **with Tailscale disabled**, and prove remaining platform pieces still deploy via Argo CD. MagicDNS and `kubectl port-forward` must not be required for that path.

## Non-goals

- Changing CI `dr-test` defaults in this slice (Proxmox `k3d-runner` + host Tailscale stays as today until a follow-up)
- Dummy OIDC Secrets so OIDC apps stay Healthy without Layer-3 (rejected: turn those apps off instead)
- Replacing MagicDNS APP_URL / OIDC issuer strings in prod or `examples/complete`
- In-cluster Terraform / Job that calls Pocket ID
- Making every day-2 app reachable in a browser without Tailscale

## Decisions

| Choice | Decision |
| --- | --- |
| Flag | `DR_NO_TAILSCALE=1` drives offline provision; `just ci-e2e-offline` sets it |
| Tailscale operator | `tailscale_operator_enabled=false` when flag set (today hardcoded `true` in DR `main.tf`) |
| TF Ingress | Every `kubernetes_ingress_v1.*_tailscale` also gated on `tailscale_operator_enabled` (no orphan Ingress without class) |
| MagicDNS from TF | Off: `pocketid_oidc_enabled=false`, `coder_template_enabled=false` |
| OIDC / IdP apps | Off (option 2): no Pocket ID Layer-3; disable coder, backstage, onetimesecret, mailpit, homepage/pocket-id/coder/backstage/OTS Argo entries |
| What stays on | Argo CD, SOPS, Reloader, CNPG (+ host Garage), in-cluster Garage / Verdaccio (no TS Ingress) |
| Wait | Argo Synced+Healthy for the **enabled** roster only (`ARGO_WAIT_APPS` allowlist or equivalent) |
| Host reachability | CNPG ↔ S3 via `host.k3d.internal:19091` (pod → host). Optional smoke: probe pod → `host.k3d.internal:<published-port>` when k3d publishes LB ports |
| Port-forward | **Forbidden** on this path (including Pocket ID API) |
| CI with Tailscale | Unchanged until a later change explicitly opts CI into `DR_NO_TAILSCALE` |

## Why not host.k3d.internal for every check

`host.k3d.internal` resolves **inside the cluster to the worker host** (same idea as `host.docker.internal`). It is correct for Garage/S3. It is **not** a short name for ClusterIP Services from the host. App deploy proof is Argo health; optional HTTP smoke uses hairpin via published k3d ports + `host.k3d.internal` from a probe pod, not port-forward.

## Terraform providers that need MagicDNS today

| Provider | Needs MagicDNS HTTP? | Offline DR |
| --- | --- | --- |
| `pocketid` | Yes (`pocket_id_app_url`) when Layer-3 on | `pocketid_oidc_enabled=false` |
| `coderd` | Yes (`coder_access_url`) when templates on | `coder_template_enabled=false` |
| `argocd` | No (kube port-forward in provider) | Leave as-is |
| `kubernetes` / `helm` | No | Leave as-is |
| `tailscale` | No MagicDNS; needs api.tailscale.com when operator on | `tailscale_operator_enabled=false` |

MagicDNS strings in ConfigMaps (`APP_URL`, `CODER_ACCESS_URL`, …) are write-only at apply time; offline DR avoids creating those workloads instead of rewriting URLs.

## Offline disable set

When `DR_NO_TAILSCALE=1`, provision must pass (at least):

- `tailscale_operator_enabled=false`
- `pocketid_oidc_enabled=false`
- `coder_template_enabled=false`
- `coder_enabled=false`
- `backstage_enabled=false`
- `onetimesecret_enabled=false`
- `mailpit_enabled=false`

Argo profile overlay for offline (new `features.dr-*-offline.yaml` **or** the same `dr-source` / `dr-recovery` overlays when env selects an offline profile name) must set `enabled: "false"` for:

- `platform-pocket-id` (+ database/secrets rows as needed so nothing waits on IdP)
- `app-homepage`
- `platform-coder` / `platform-coder-database` / `platform-coder-secrets`
- `app-backstage` / `app-backstage-db-role` / `app-backstage-secrets`
- `app-onetimesecret` / database / secrets
- Hermes roster / related rows if present

Keep enabled (unless already off): `platform-cnpg-*`, SOPS, Reloader, Verdaccio + in-cluster object storage as today for DR.

Exact profile mechanism (separate `argocd_features_profile` values vs env-driven overlay files) is an implementation detail; must not require MagicDNS.

## Architecture

```text
  DR_NO_TAILSCALE=1
       │
       ├─ TF: no Tailscale operator / no TS Ingress / no Layer-3 / no coderd templates
       ├─ Argo: CNPG + SOPS + Reloader + Verdaccio (no OIDC apps)
       │
  [host] compose Garage :19091
       ^
       │ host.k3d.internal:19091
  k3d source ──Backup──► S3 prefix
  k3d recovery ─Restore─► same prefix
       │
       └─ restore-check (marker)
```

## Just / scripts

- Add `ci-e2e-offline` (or document `DR_NO_TAILSCALE=1 just ci-e2e`) that runs the same Garage → source → marker → backup → recovery → restore-check sequence with the flag set.
- `provision.sh`: honor `DR_NO_TAILSCALE`; do **not** start Pocket ID port-forward; do **not** wait on MagicDNS.
- `wait-argo-healthy.sh`: support allowlist (`ARGO_WAIT_APPS`) so offline does not wait on disabled apps; default (no env) keeps current “all Applications” behavior for TS-on runs.
- Isolation tests: assert offline wiring exists; assert CI workflow does **not** set `DR_NO_TAILSCALE` until a follow-up explicitly moves CI.

## Success criteria (local)

1. With no Tailscale daemon / no operator in cluster: `just ci-e2e-offline` completes `restore-check` PASS.
2. Enabled Argo apps are Synced+Healthy; disabled OIDC/TS apps are not required.
3. No step uses `kubectl port-forward` for Pocket ID or other app APIs on this path.
4. CNPG backup/restore uses `http://host.k3d.internal:19091`.
5. Default `ci-e2e` / CI without the flag remain able to use Tailscale as today.

## Error handling

- If `DR_NO_TAILSCALE=1` but an OIDC-required app stays enabled in the Argo overlay, wait must fail clearly (missing Secret / CrashLoop), not hang on MagicDNS.
- If Tailscale Ingress resources are still planned with operator off, plan/apply must not create them (gated `count`).

## Testing

- Isolation: flag plumbing, Ingress gated on operator, offline overlay disables the OIDC set, wait allowlist honored.
- Local live: one full `ci-e2e-offline` on the developer machine / sandbox k3d.
- CI Tailscale path: unchanged in this slice.
