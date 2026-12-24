# Agent notes: Argo CD applications

Moved verbatim from `AGENTS.md` (loaded lazily; `AGENTS.md` links here).

## ArgoCD applications

Bootstrap ([ADR-003](../decisions/ADR-003-two-command-platform-bootstrap.md)):

1. `terraform apply` — **platform** (Argo CD, Tailscale,
   sops-secrets-operator + age key Secret, bootstrap Secrets, cloud APIs) and,
   when `argocd_root_app_enabled` (default `true`), the **root** Application
   from `argocd/root-app.yaml` via `kubernetes_manifest.argocd_root`
2. Break-glass: `kubectl apply -f argocd/root-app.yaml` if the TF flag is off.
   That file is the prod profile. On k3d it resets `spec.source.path` off
   `argocd/profiles/k3d`; re-run `just provision` instead.

**Code repo URL and revision (ADR-034 phase 2).** Terraform sets `root`
`spec.source.repoURL` from `argocd_github_repo_url` and `targetRevision` from
`argocd_code_revision` (default `HEAD`; empty also renders `HEAD`). The same
two values reach every ApplicationSet generator, the hermes list element and
the generator `values` (`codeRepoUrl`, `codeRevision`) through kustomize
patches (`terraform/argocd.tf`; `scripts/check-argocd-code-repo.sh` keeps the
paths and Git defaults in sync). Git keeps the working defaults, so a plain
`kubectl apply -f argocd/root-app.yaml` still renders, but drops the patches
(as ADR-035 already says). Non-prod also rewrites `spec.source.path` via
`argocd_features_profile` (`k3d` → `argocd/profiles/k3d`).

**`root` `targetRevision` (SSA / field managers).**

Do **not** change `root` with plain `kubectl patch` / `kubectl edit` — that
registers field manager `kubectl-patch` on `.spec.source.targetRevision`. The
next `terraform apply` / `just provision` then fails with:

```text
Apply failed with 1 conflict: conflict with "kubectl-patch" using
argoproj.io/v1alpha1: .spec.source.targetRevision
```

Reclaim the field for Terraform (manager name **`Terraform`**, capital T —
matches the kubernetes provider), then provision. Use the revision from
`root-app.yaml` (usually `HEAD`) unless you are only clearing the conflict
before TF resets it:

```bash
eval "$(just k3d-env)"
REV=HEAD   # must match argocd/root-app.yaml for a clean TF apply
kubectl -n argocd get application root -o yaml \
  | yq ".spec.source.targetRevision = \"$REV\"
      | del(.metadata.resourceVersion, .metadata.uid, .metadata.generation,
           .metadata.creationTimestamp, .metadata.managedFields, .status)" \
  | kubectl apply --server-side --force-conflicts --field-manager=Terraform -f -
mise exec -- just provision
```

Permanent pins belong in `argocd/root-app.yaml` + Terraform apply. Prefer
merging the branch so `HEAD` has the manifests over a long-lived live pin.

**Prefer Git over scripts for GitOps state.** If a cluster-side GitOps value
(an Argo Application/ApplicationSet `revision`/`targetRevision`, a feature
flag, a manifest field) can be set by editing a committed file and letting
Terraform/Argo apply it, do that. Do **not** add `kubectl`/`yq`/`patch`
mutators that rewrite live objects to work around a hardcoded value. Runtime
mutation is a last resort, only when Git genuinely cannot express the value
(e.g. testing an unmerged branch), and then it must be temporary with a
documented revert. ([ADR-033](../decisions/ADR-033-prefer-git-over-runtime-scripts.md))

Greenfield: `kubernetes_manifest` needs CRDs at plan time. On `examples/complete/`,
keep `argocd_root_app_enabled` and `tailscale_dnsconfig_enabled` false, apply,
then set them true. Sequence: [examples/complete/README.md](../../examples/complete/README.md).

Day-2 apps are toggled in Git (ADR-002, amended by ADR-003 for platform ownership):

- `argocd/root-app.yaml` → syncs `argocd/bootstrap/` (ApplicationSet only; k3d
  uses `argocd/profiles/k3d` via `argocd_features_profile`)
- `argocd/config/features.yaml` — `enabled` / `autoSync` / `sourcePath` / `wave`.
  Global unless a profile overlay (`features.<profile>.yaml`) sets `enabled`
  (and optionally `valueFiles`; ADR-026).
- Workload paths under `argocd/` (and stubs under `argocd/apps/stubs/`)
- Keep TF-owned platform chart entries (`platform-sops-secrets-operator`)
  `enabled: "false"` while Terraform owns those Helm releases. CNPG operator
  is Argo-owned (`platform-cnpg-operator` enabled).

Prefer flipping `enabled` in `features.yaml` (or a profile overlay) over deleting Application files.

**Holding an app still** (restore, manual DB work): Applications belong to the
ApplicationSet, which writes back `spec.syncPolicy` within a minute, so
patching `automated` off does not stick, and self-heal returns a scaled-down
Deployment. For a short window pause the controller:
`kubectl -n argocd scale statefulset/argocd-application-controller --replicas=0`
(every app stops reconciling; scale back to 1 when done). For a longer one,
merge `autoSync: "false"` for the row in the overlay first.
Disabling an app preserves cluster resources (`preserveResourcesOnDeletion`);
full uninstall is a separate explicit step.

Do **not** reintroduce **day-2 apps** as Terraform `kubernetes_manifest` (CRD
chicken-egg on first apply; ADR-003). The **root** Application is the allowed
exception. Platform Secrets/Helm stay in Terraform.
Day-2 app credentials are encrypted `SopsSecret` CRs (ADR-005) in
`argocd/apps/<app>/secrets/`, synced by the app row's `secretsPath`; workloads
that read them carry Reloader annotations (ADR-015). Procedure: the
[`changing-app-secrets`](../../.agents/skills/changing-app-secrets/SKILL.md)
skill.

### Argo CD SSO (Pocket ID)

See [ADR-012](../decisions/ADR-012-argocd-pocket-id-oidc.md). Argo CD talks
to Pocket ID directly (`oidc.config`). Dex is off. Group `argocd-admins` and
client `argocd` are pocket-id-operator CRs (ADR-037), created once the IdP is
Healthy; Argo CD reads Secret `argocd-oidc`. Callback is `https://argocd.<tailnet>.ts.net/auth/callback`.
Add the human user to `argocd-admins` in the Pocket ID UI. Local `admin`
remains break-glass. `argocd_github_token` only clones the repo; Backstage
reuses it read-only (`Secret/backstage-github`, ADR-018 §5). Keep it
fine-grained, Contents: read on this repo only.

### Argo CD MCP (Cursor)

See [docs/argocd-mcp-cursor.md](../argocd-mcp-cursor.md). Project
`.cursor/mcp.json` + `.env` (`ARGOCD_BASE_URL`, `ARGOCD_API_TOKEN`). Generate
a token for the Terraform-managed `cursor-mcp` account (UI or CLI).

