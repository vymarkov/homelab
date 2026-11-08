# OneTimeSecret oauth2-proxy sidecar (Pocket ID gate) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Require Pocket ID login for all OneTimeSecret traffic by adding an oauth2-proxy sidecar, disabling native OTS SSO (SSRF Guard blocker), and proving it on k3d.

**Architecture:** Ingress → Service port 4180 → oauth2-proxy sidecar → `http://127.0.0.1:3000` (OTS). Proxy OIDC to Pocket ID MagicDNS. Valkey STS unchanged. Amend ADR-028 for the proxy exception.

**Tech Stack:** app-template 4.6.2, oauth2-proxy v7.15.6, Pocket ID OIDC, Terraform pocketid + kubernetes Secrets, Argo CD, k3d.

**Spec:** `docs/superpowers/specs/2026-11-07-onetimesecret-oauth2-proxy-sidecar-design.md`

## Global Constraints

- Sidecar image: `quay.io/oauth2-proxy/oauth2-proxy:v7.15.6@sha256:c3415e8660af553f5e18f5d90db050614c02493c0ac6260ac59442f6d9b12048` (multi-arch index)
- Sidecar listen **4180**; upstream `http://127.0.0.1:3000`; no skip-auth paths
- Pocket ID callback: `https://<HOST>/oauth2/callback` (replace `/auth/sso/oidc/callback`)
- Group `onetimesecret-users` only
- OTS: `AUTH_SSO_ENABLED=false`; remove SSO-only UI flags; drop unused `OIDC_*` env from OTS container
- `cookie_secret` in TF Secret `onetimesecret-oidc` (random; not git Sops)
- NetworkPolicy port **4180** (`local.onetimesecret_port`)
- Required live k3d verify (AGENTS.md); evidence `artifacts/onetimesecret-oauth2-proxy-k3d-verify.md`
- Never commit decrypted secrets / OTP / age keys
- Commit steps optional unless the user asked to commit
- Do not apply prod `terraform/` against k3d

## File map

| Path | Responsibility |
| --- | --- |
| `argocd/apps/onetimesecret/values.yaml` | Sidecar container, Service:4180, SSO off, Reloader |
| `terraform/pocketid-oidc.tf` | Callback URL + `cookie_secret` on Secret |
| `terraform/onetimesecret.tf` | `onetimesecret_port = 4180` |
| `terraform/network-policies.tf` | Uses `local.onetimesecret_port` (follows) |
| `docs/decisions/ADR-028-onetimesecret.md` | Guard + sidecar exception |
| `docs/superpowers/specs/2026-11-07-onetimesecret-oauth2-proxy-sidecar-design.md` | Status → approved + plan path |
| `artifacts/onetimesecret-oauth2-proxy-k3d-verify.md` | Live evidence (gitignored OK) |

---

### Task 1: ADR-028 + design status

**Files:**
- Modify: `docs/decisions/ADR-028-onetimesecret.md`
- Modify: `docs/superpowers/specs/2026-11-07-onetimesecret-oauth2-proxy-sidecar-design.md`

**Interfaces:**
- Produces: ADR documents Guard blocker, sidecar exception, callback `/oauth2/callback`, native SSO off, colonel deferred, NP 4180

- [ ] **Step 1: Amend ADR-028**

In Recommendation/Decision/Consequences/Findings:

1. Record k3d finding: `Onetime::Http::Guard` blocks Tailscale CGNAT for OIDC discovery (`blocked address 100.x`).
2. Replace “Do not put oauth2-proxy in front” with: **OTS-only exception** — oauth2-proxy **sidecar** gates all Ingress traffic; native OmniAuth SSO **disabled**.
3. Callback → `/oauth2/callback`; Service/NP port **4180**.
4. Colonel / OTS Customer JIT via Pocket ID **deferred** while native SSO is off.
5. Point to this design spec + plan.

- [ ] **Step 2: Spec status**

Set design header Status to:

`approved; plan at docs/superpowers/plans/2026-11-07-onetimesecret-oauth2-proxy-sidecar-plan.md`

- [ ] **Step 3: Optional commit**

```bash
git add docs/decisions/ADR-028-onetimesecret.md \
  docs/superpowers/specs/2026-11-07-onetimesecret-oauth2-proxy-sidecar-design.md
git commit -m "$(cat <<'EOF'
docs(onetimesecret): ADR-028 oauth2-proxy sidecar exception

EOF
)"
```

---

### Task 2: Terraform — callback, cookie_secret, port 4180

**Files:**
- Modify: `terraform/pocketid-oidc.tf` (onetimesecret client + Secret)
- Modify: `terraform/onetimesecret.tf` (`onetimesecret_port`)

**Interfaces:**
- Consumes: `local.onetimesecret_url`, `local.pocket_id_app_url`
- Produces: callback `/oauth2/callback`; Secret keys `client_id`, `client_secret`, `cookie_secret`; NP port 4180

- [ ] **Step 1: Port local**

In `terraform/onetimesecret.tf`:

```hcl
  onetimesecret_port    = 4180
```

- [ ] **Step 2: Callback**

In `pocketid_client.onetimesecret`:

```hcl
  callback_urls = ["${local.onetimesecret_url}/oauth2/callback"]
```

- [ ] **Step 3: cookie_secret**

Add (near the OTS OIDC resources in `terraform/pocketid-oidc.tf`):

```hcl
resource "random_password" "onetimesecret_oauth2_proxy_cookie" {
  count   = var.pocketid_oidc_enabled && var.onetimesecret_enabled ? 1 : 0
  length  = 32
  special = false
}
```

Extend `kubernetes_secret_v1.onetimesecret_oidc` `data`:

```hcl
    client_id     = pocketid_client.onetimesecret[0].id
    client_secret = pocketid_client.onetimesecret[0].client_secret
    cookie_secret = random_password.onetimesecret_oauth2_proxy_cookie[0].result
```

`hashicorp/random` is already used (`random_password.argocd_admin`, etc.) — no new provider.

- [ ] **Step 4: ConfigMap redirect URL**

In `kubernetes_config_map_v1.onetimesecret_config` `data` (`terraform/onetimesecret.tf`):

```hcl
  data = {
    HOST                       = local.onetimesecret_host
    OIDC_ISSUER                = local.pocket_id_app_url
    OAUTH2_PROXY_REDIRECT_URL  = "${local.onetimesecret_url}/oauth2/callback"
  }
```

Group gate stays on `pocketid_client.onetimesecret.allowed_user_groups` (no oauth2-proxy `--allowed-group` required).

- [ ] **Step 5: Validate**

```bash
devbox run -- terraform -chdir=examples/complete fmt -check \
  ../../terraform/onetimesecret.tf ../../terraform/pocketid-oidc.tf || \
  devbox run -- terraform fmt terraform/onetimesecret.tf terraform/pocketid-oidc.tf
devbox run -- terraform -chdir=examples/complete validate
```

Expected: Success. Do **not** apply (Task 4).

- [ ] **Step 6: Optional commit**

```bash
git add terraform/onetimesecret.tf terraform/pocketid-oidc.tf
git commit -m "$(cat <<'EOF'
feat(onetimesecret): oauth2-proxy callback and cookie secret

EOF
)"
```

---

### Task 3: Helm values — sidecar + Service 4180 + SSO off

**Files:**
- Modify: `argocd/apps/onetimesecret/values.yaml`

**Interfaces:**
- Consumes: Secret `onetimesecret-oidc` keys `client_id`, `client_secret`, `cookie_secret`; ConfigMap `onetimesecret-config` key `OIDC_ISSUER` (for proxy only)
- Produces: containers `oauth2-proxy` + `ots`; Service http → 4180

- [ ] **Step 1: Disable native SSO on OTS container**

Set:

```yaml
          AUTH_SSO_ENABLED: "false"
          AUTH_SSO_ONLY: "false"
```

Remove from the **ots** container env (proxy uses them instead):

- `OIDC_ISSUER`, `OIDC_CLIENT_ID`, `OIDC_CLIENT_SECRET`, `OIDC_DISPLAY_NAME`, `OIDC_TRUST_EMAIL_FOR_LINKING`

Keep `AUTHENTICATION_MODE: full` and other non-SSO env as today.

- [ ] **Step 2: Add oauth2-proxy container**

Under `controllers.ots.containers`, add sibling `oauth2-proxy` (same pod as `ots`):

```yaml
      oauth2-proxy:
        image:
          repository: quay.io/oauth2-proxy/oauth2-proxy
          tag: v7.15.6@sha256:c3415e8660af553f5e18f5d90db050614c02493c0ac6260ac59442f6d9b12048
        args:
          - --http-address=0.0.0.0:4180
          - --metrics-address=0.0.0.0:44180
          - --upstream=http://127.0.0.1:3000
          - --provider=oidc
          - --email-domain=*
          - --cookie-secure=true
          - --cookie-httponly=true
          - --cookie-samesite=lax
          - --reverse-proxy=true
          - --pass-access-token=false
          - --set-authorization-header=false
          - --skip-provider-button=true
          - --oidc-email-claim=email
          - --code-challenge-method=S256
        env:
          OAUTH2_PROXY_OIDC_ISSUER_URL:
            valueFrom:
              configMapKeyRef:
                name: onetimesecret-config
                key: OIDC_ISSUER
          OAUTH2_PROXY_CLIENT_ID:
            valueFrom:
              secretKeyRef:
                name: onetimesecret-oidc
                key: client_id
          OAUTH2_PROXY_CLIENT_SECRET:
            valueFrom:
              secretKeyRef:
                name: onetimesecret-oidc
                key: client_secret
          OAUTH2_PROXY_COOKIE_SECRET:
            valueFrom:
              secretKeyRef:
                name: onetimesecret-oidc
                key: cookie_secret
          OAUTH2_PROXY_REDIRECT_URL:
            valueFrom:
              configMapKeyRef:
                name: onetimesecret-config
                key: OAUTH2_PROXY_REDIRECT_URL
        ports:
          - name: http
            containerPort: 4180
          - name: metrics
            containerPort: 44180
        probes:
          liveness:
            enabled: true
            custom: true
            spec:
              httpGet:
                path: /ping
                port: 4180
          readiness:
            enabled: true
            custom: true
            spec:
              httpGet:
                path: /ready
                port: 4180
        # v1 accepts a short 502 window until OTS /health is up (design).
        resources:
          requests:
            cpu: 10m
            memory: 32Mi
          limits:
            cpu: 200m
            memory: 128Mi
        securityContext:
          allowPrivilegeEscalation: false
          capabilities:
            drop: [ALL]
          readOnlyRootFilesystem: true
```

If app-template rejects `ports:` shape, use the chart’s documented container port field for 4.6.2 while keeping containerPort 4180 named for the Service.

- [ ] **Step 3: Service port 4180**

```yaml
service:
  ots:
    controller: ots
    type: ClusterIP
    ports:
      http:
        port: 4180
```

Ensure the Service targets the **oauth2-proxy** container port (not ots:3000). Put `name: http` / `containerPort: 4180` only on the sidecar; OTS keeps `name: ots` / `containerPort: 3000` for probes only (not Service-exposed).

- [ ] **Step 4: Reloader annotation**

Keep:

```yaml
      secret.reloader.stakater.com/reload: "onetimesecret,onetimesecret-oidc"
      configmap.reloader.stakater.com/reload: "onetimesecret-config"
```

- [ ] **Step 5: helm template + kubeconform**

```bash
devbox run -- helm template app-onetimesecret bjw-s/app-template --version 4.6.2 \
  -f argocd/apps/onetimesecret/values.yaml \
  -f argocd/apps/onetimesecret/values-k3d.yaml \
  -n platform-apps >/tmp/ots-proxy.yaml
grep -E 'containerPort: 4180|port: 4180|oauth2-proxy|AUTH_SSO_ENABLED' /tmp/ots-proxy.yaml | head -40
docker run --rm -i ghcr.io/yannh/kubeconform:v0.6.7 -strict < /tmp/ots-proxy.yaml
```

Expected: kubeconform OK; Deployment has `oauth2-proxy` + `ots`; Service `port: 4180`.

- [ ] **Step 6: Optional commit**

```bash
git add argocd/apps/onetimesecret/values.yaml
git commit -m "$(cat <<'EOF'
feat(onetimesecret): add oauth2-proxy sidecar and disable native SSO

EOF
)"
```

---

### Task 4: REQUIRED — live k3d verify

**Files:**
- Create: `artifacts/onetimesecret-oauth2-proxy-k3d-verify.md` (may stay untracked)

**Interfaces:**
- Consumes: Tasks 1–3 on branch pushed for Argo; TF apply `examples/complete`

- [ ] **Step 1: Preconditions**

```bash
docker info >/dev/null
eval "$(devbox run -- just k3d-env)"
kubectl get nodes
```

Expected: `k3d-homelab-sandbox` Ready. Stop if unavailable.

- [ ] **Step 2: Push + TF apply**

Push branch so Argo can sync. Apply `examples/complete` with `onetimesecret_enabled=true` and correct `env`/`ts_suffix` so ConfigMap redirect URL and Pocket ID callback match the Ingress host.

Expected: `onetimesecret-config` has `OAUTH2_PROXY_REDIRECT_URL`; Secret has `cookie_secret`; Pocket ID client callback is `/oauth2/callback`.

- [ ] **Step 3: Wait for rollout**

```bash
kubectl -n platform-apps rollout status deploy -l app.kubernetes.io/instance=app-onetimesecret --timeout=5m
kubectl -n platform-apps get deploy,svc,ingress -l app.kubernetes.io/instance=app-onetimesecret
```

Expected: Ready; Service port 4180; Ingress host `onetimesecret-<env>`.

- [ ] **Step 4: Unauthenticated gate**

```bash
curl -sS -o /dev/null -w '%{http_code} %{redirect_url}\n' \
  "https://onetimesecret-<env>.<tailnet>.ts.net/"
```

Expected: 302/403 to Pocket ID (or oauth2-proxy sign-in), **not** the OTS paste UI.

- [ ] **Step 5: Authenticated share/reveal**

Browser (Playwright on tailnet worker if needed): log in as user in `onetimesecret-users` with verified email. Then share + reveal once; second reveal 404. Confirm no native “Sign in with Pocket ID” OTS button.

- [ ] **Step 6: Evidence**

Write `artifacts/onetimesecret-oauth2-proxy-k3d-verify.md` with PASS/FAIL per step. No secrets/OTP.

- [ ] **Step 7: Optional commit** — only docs if any; do not commit secrets.

---

## Self-review (plan vs spec)

| Spec item | Task |
| --- | --- |
| Sidecar oauth2-proxy full gate | Task 3 |
| Callback `/oauth2/callback` + cookie_secret | Task 2 |
| Native SSO off | Task 3 |
| NP / Service 4180 | Tasks 2–3 |
| ADR-028 amend | Task 1 |
| Required k3d verify | Task 4 |

No product TBD remains; flag defaults above are locked for implementers.
