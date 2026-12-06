# Agent notes: Tailscale certificates on the local k3d cluster

Loaded lazily; `AGENTS.md` links here.

## Why this matters

Every Tailscale Ingress gets its own Let's Encrypt certificate, issued by the
operator proxy (`ts-*` StatefulSet in `tailscale-system`) for that exact
hostname. Let's Encrypt rate-limits issuance, and a name that hit the limit
cannot be reissued until the window passes. A new cert is therefore not free:
anything that creates a **new Ingress, a new proxy or a new hostname** spends
the budget, and a name that is already limited stays broken for days.

The k3d cluster (`homelab-sandbox`) is long-lived for this reason. **Reuse it;
do not recreate it.**

## Rules

1. **Reuse the running cluster.** `eval "$(just k3d-env)"`, then
   `kubectl get nodes`. Do not run `just k3d-down` / `just destroy`, and do not
   delete the cluster, a Tailscale-class Ingress, its namespace or its `ts-*`
   proxy just to start clean. Remove only what you created: Services, test
   users, Serve routes, containers.
2. **Look before you apply.** Before `just provision`, `terraform apply` or any
   Argo change, check that nothing with a certificate would be replaced:

   ```bash
   eval "$(devbox run -- just k3d-env)"
   kubectl get ingress -A | grep -i tailscale
   kubectl -n tailscale-system get pods | grep '^ts-'
   devbox run -- terraform -chdir=examples/complete plan   # no replace/destroy of an Ingress, namespace or ts-* proxy
   ```

   If an Ingress, namespace or proxy would be recreated, or a hostname, `env`
   or `tsSuffix` would change, **stop and ask the owner**.
3. **Do not change an Ingress host on a tracked branch.** Argo's root app reads
   the branch in `argocd_code_revision`. A push that changes an Ingress host or
   `tls.hosts` on a branch a cluster already tracks is applied at once and the
   new name needs a new cert. Do not point `argocd_code_revision` at a branch
   that changes one.
4. **Do not toggle an app that owns an Ingress to retest.** Disabling and
   re-enabling it (for example `app-t3-relay`, ADR-038, PR #137) prunes the
   Ingress and proxy, and the next enable requests a new cert. Rerun the smoke on the
   running app instead.
5. **Prefer tests that need no cert:** `kubectl port-forward`, an in-cluster
   Service, a throwaway pod, or a hostname that already has a cert.
6. **Never commit a workaround hostname.** `argocd/` must not hard-code a
   tailnet, base domain or worker name (ADR-035); `check-homepage-appset.sh`
   rejects it. A temporary "fresh hostname" commit on a tracked branch also
   turns CI red.
7. **If a name is already rate-limited, tell the owner.** Do not rename it
   silently and do not work around it by recreating the cluster.

## Quick check after a change

```bash
kubectl get ingress -A | grep -i tailscale          # same hosts as before
kubectl -n tailscale-system get pods | grep '^ts-'   # same proxies, no fresh restarts
```

Related: [docs/k3d-dev-cluster.md](../k3d-dev-cluster.md),
[ADR-035](../decisions/ADR-035-argo-cluster-parameters.md) (no tailnet names in
`argocd/`), ADR-038 (T3 relay, PR #137: Ingress owned by the app, disable
removes the cert; link it here once merged).
