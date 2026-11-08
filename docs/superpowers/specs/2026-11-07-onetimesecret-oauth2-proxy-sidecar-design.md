# Design: Gate OneTimeSecret with Pocket ID via oauth2-proxy sidecar

- **Date:** 2026-11-07
- **Status:** approved; plan at docs/superpowers/plans/2026-11-07-onetimesecret-oauth2-proxy-sidecar-plan.md
- **Related:** [ADR-028](../../decisions/ADR-028-onetimesecret.md),
  [ADR-006](../../decisions/ADR-006-pocket-id-oidc-deploy-order.md),
  [open-questions design](./2026-11-07-onetimesecret-open-questions-design.md),
  issue #67, k3d evidence `artifacts/onetimesecret-k3d-verify.md`

## Problem

ADR-028 chose **native** OTS → Pocket ID OIDC. On k3d (and the same shape
on prod), OTS v0.26.19 `Onetime::Http::Guard` blocks OIDC discovery when
`OIDC_ISSUER` resolves to Tailscale CGNAT (`100.64.0.0/10`). Sign-in fails with
`auth_error=sso_failed` / `blocked address 100.x for pocket-id-….ts.net`.

ClusterIP discovery still advertises the MagicDNS `issuer`, so an internal
issuer URL does not help. Tailscale Funnel alone does not change in-pod
MagicDNS resolution to public IPs.

Owner wants **Pocket ID required before any use of OTS** (create, reveal, UI,
API) — not Tailscale-only edge trust with broken in-app SSO.

## Goals

1. Every request to OTS through Tailscale Ingress requires a Pocket ID session
   (group `onetimesecret-users`).
2. Avoid OTS native OmniAuth → Pocket ID (Guard collision).
3. Minimal change to existing OTS + Valkey Deployment shape: **sidecar**, not a
   second Ingress app.
4. Amend ADR-028 to document the Guard blocker and the oauth2-proxy exception.

## Non-goals

- Making Pocket ID publicly reachable on the internet.
- Patching/forking OTS Guard or waiting on an upstream allowlist.
- Separate oauth2-proxy Deployment (rejected in favor of sidecar).
- Path allowlists for anonymous reveal (full gate).
- OTS in-app Customer JIT / colonel via Pocket ID in this change (native SSO
  off; colonel deferred).
- Changing Valkey, CNPG, SMTP, or Homepage group.

## Locked decisions

| Topic | Choice |
| --- | --- |
| Success meaning | Pocket ID login **required** for all OTS use |
| Mechanism | **oauth2-proxy sidecar** (reopen ADR-028 “no proxy”) |
| Reveal links | Also require Pocket ID (no skip-auth) |
| Native OTS SSO | **Off** |
| OTS accounts / colonel | Edge gate only in v1; colonel deferred |

## Approach chosen

**oauth2-proxy as a sidecar** in the OTS Deployment: Ingress → Service:4180
(sidecar) → `http://127.0.0.1:3000` (OTS). Proxy speaks OIDC to Pocket ID
MagicDNS (no OTS Guard on that path).

Rejected:

| Approach | Why not |
| --- | --- |
| Separate oauth2-proxy Deployment | Owner chose sidecar |
| Public Pocket ID + native OTS OIDC | Owner declined; IdP exposure |
| Patch OTS Guard / private-issuer allowlist | Owner declined for this pass |
| Keep native SSO button + Tailscale-only gate | Does not meet “require Pocket ID” |

## Design

### Architecture

```text
Tailscale client
       │
       ▼
Ingress (host onetimesecret${ts_suffix})
       │
       ▼
Service app-onetimesecret-ots :4180
       │
       ▼
Pod: oauth2-proxy (:4180) ──OIDC──► Pocket ID (MagicDNS)
         │ upstream
         ▼
       ots (:3000) ──► Valkey (unchanged STS)
```

- Valkey StatefulSet unchanged.
- NetworkPolicy: `tailscale-system` → TCP **4180** on OTS pods (update from 3000).

### Identity and cookies

- Pocket ID client `onetimesecret`: callback  
  `https://<HOST>/oauth2/callback` (replace `/auth/sso/oidc/callback`).
- Group `onetimesecret-users` unchanged; only members pass the proxy.
- oauth2-proxy: provider OIDC, issuer `local.pocket_id_app_url`,  
  `--upstream=http://127.0.0.1:3000`, Secure cookies, no skip-auth routes.
- TF Secret `onetimesecret-oidc` supplies `client_id` / `client_secret` to the
  sidecar. Add `cookie_secret` (SopsSecret key or TF) for the proxy.
- OTS env: `AUTH_SSO_ENABLED=false` (and remove SSO-only UI). App
  `AUTH_REQUIRED` may stay `false`; the sidecar is the gate.
- Reloader: list Secrets the sidecar mounts (oidc + cookie secret) on the
  Deployment annotations.

### Probes and image

- Sidecar image: `quay.io/oauth2-proxy/oauth2-proxy:v7.15.6` (pin digest at
  implement time).
- Sidecar probes: oauth2-proxy `/ping` (and ready if exposed).
- OTS container probes remain `/health` and `/health/advanced` on 3000.
- Prefer sidecar readiness that fails until OTS `/health` on localhost is up,
  or accept short 502 window and document it.

### Error handling / ops

- Unauthenticated browser → oauth2-proxy redirect to Pocket ID → callback →
  upstream.
- API clients without a session cookie get 401/302 from the proxy (not OTS).
- If Pocket ID is down, OTS is unreachable through Ingress (fail closed).
- Native SSO failure mode goes away with SSO disabled.

### Testing (required k3d — AGENTS.md)

1. Unauthenticated `GET https://<HOST>/` (or share API) → auth redirect, no
   paste UI without login.
2. User in `onetimesecret-users` (email verified) completes Pocket ID login →
   share + one-time reveal works; second reveal 404.
3. Sign-in page does **not** offer broken native “Sign in with Pocket ID”.
4. Record evidence in `artifacts/onetimesecret-oauth2-proxy-k3d-verify.md` (no
   secrets/OTP).

## Doc follow-ups

1. This design spec.
2. Amend ADR-028: Guard finding; oauth2-proxy sidecar exception; callback path;
   native SSO off; colonel deferred; NP port 4180.
3. Implementation plan via `writing-plans` after user approves this file.

## Open items for the plan only

- Exact oauth2-proxy flags (`email_domains`, `oidc_issuer_url` vs
  `login_url`/`redeem_url`, cookie name).
- Digest pin for `v7.15.6`.
- Whether `cookie_secret` lives in the existing SopsSecret or a dedicated key.
- Sidecar resource requests/limits.
