# ADR-015: Stakater Reloader restarts pods when an opted-in Secret or ConfigMap appears or changes

## Status

Accepted

## Date

2026-10-19

## Context

[ADR-013](ADR-013-homepage-dashboard.md) (PR #42) makes Homepage mandatory
from the **first** `terraform apply`: Terraform always creates the
`homepage` namespace / Ingress / `homepage-public` ConfigMap (no enable
toggle), and `app-homepage` is `enabled: "true"` in
`argocd/config/features.yaml`. The OIDC credentials cannot exist that
early:

- `pocketid_client.homepage` and `Secret/homepage-oidc` (`client_id`,
  `client_secret`) are created by Terraform only when
  `pocketid_oidc_enabled = true`. That needs a live Pocket ID API, and Argo CD
  deploys Pocket ID only **after** bootstrap. So the Secret appears on the
  **second** apply. Seeding it from Terraform is the documented
  [ADR-005](ADR-005-sops-in-cluster.md) exception for Pocket ID clients
  created in the same Terraform root (Layer 3).
- `argocd/apps/homepage/deployment.yaml` reads the credentials as env
  (`HOMEPAGE_OIDC_CLIENT_ID`, `HOMEPAGE_OIDC_CLIENT_SECRET` via
  `secretKeyRef`, `optional: true`), so the pod starts and is Ready without
  them. Login is **always on**: `HOMEPAGE_AUTH_ENABLED=true` is set even
  before `homepage-oidc` exists (ADR-013 §4, §5). On k3d, Homepage v2.4.0
  returned **307** to `/auth/signin` for unauthenticated `/` and
  `/api/services` both with and without `homepage-oidc`. The dashboard is
  not reachable without a login at any point.
- Kubernetes resolves `secretKeyRef` env **only when the container starts**.
  When `homepage-oidc` is created later, the running pod keeps the empty
  `HOMEPAGE_OIDC_CLIENT_ID` / `HOMEPAGE_OIDC_CLIENT_SECRET`. Until something
  restarts the pod, Homepage shows its sign-in page but **sign-in cannot
  complete**, because it has no OIDC client to talk to Pocket ID with.
  Observed on k3d (Homepage v2.4.0, 2026-10-19; Reloader scaled to 0,
  `homepage-oidc` created, pod UID unchanged, OIDC env still empty):
  `/auth/signin` returns **200** with the page "Authentication error / Auth
  is disabled or misconfigured" and `providers: {}`;
  `/api/auth/providers` and `/api/auth/signin/homepage-oidc` return **500**;
  the pod log shows `OIDC auth is enabled but required settings are
  missing`; there is **no redirect to Pocket ID**. The result is a dashboard
  that nobody can log into, not an exposed one.

A manual `kubectl rollout restart` is easy to forget, and nothing in the
cluster flags the failure: the pod is Ready, Argo shows Synced/Healthy, and
unauthenticated requests get the same 307 as when OIDC works. It shows up
only when someone tries to log in. Terraform cannot
safely trigger the restart, because the Deployment is owned by Argo CD with
`selfHeal: true` (ADR-002). A Terraform change to the pod template would be
reverted, or would need Terraform and Argo to co-own the object.

Facts this ADR relies on (checked 2026-10-19):

- Reloader chart `reloader` **2.2.18** (app `v1.4.22`), repo
  `https://stakater.github.io/stakater-charts`, published 2026-09-30, is the
  latest **stable** chart. `3.0.0-beta.x` (app `v2.0.0-beta.1`) is a
  prerelease and is not used. Source: GitHub releases and chart `index.yaml`.
- Chart defaults: `reloader.reloadOnCreate: false`,
  `reloader.syncAfterRestart: false`, `reloader.reloadStrategy: default`
  (= `env-vars`), `reloader.autoReloadAll: false`,
  `reloader.watchGlobally: true`, `reloader.namespaces: []`,
  `deployment.resources: {}`.
- With the default `env-vars` strategy, Reloader injects a
  `STAKATER_<NAME>_SECRET` env var into the pod template. Argo CD reports this
  as drift (`array has extra element`), and with auto-sync it **reverts** the
  change. Reloader's own "Use Reloader with Argo CD" guide says to use
  `reloadStrategy: annotations`, which writes
  `reloader.stakater.com/last-reloaded-from` to
  `spec.template.metadata.annotations`, and to add an `ignoreDifferences`
  rule for that key.
- In v1.4.22, create events from the informer's initial list are dropped until
  the controller is initialized. So a Secret that is created while Reloader is
  down, or before Reloader first starts, triggers **no** reload unless
  `--sync-after-restart=true` is set (`internal/pkg/controller/controller.go`).
- Homepage v2.4.0 reads `HOMEPAGE_AUTH_SECRET`, `HOMEPAGE_OIDC_CLIENT_ID` and
  `HOMEPAGE_OIDC_CLIENT_SECRET` only as plain env strings. It has no `_FILE`
  variant. `HOMEPAGE_FILE_*` only substitutes placeholders in YAML config
  files, not auth settings.
- Argo CD here has no ApplicationSet Progressive Syncs (`terraform/argocd.tf`
  `applicationSet` only sets `replicas`). The `argocd.argoproj.io/sync-wave`
  that the ApplicationSet stamps on generated Applications therefore does
  **not** order one Application against another. The root app syncs only the
  ApplicationSet CR. Correctness must not depend on Reloader starting before
  Homepage.

## Decision

1. **Adopt Stakater Reloader as an Argo CD app.** Add a `features.yaml`
   entry, following the `platform-cnpg-operator` pattern (an Argo-owned
   platform Helm chart without CRDs, so there is no
   [ADR-003](ADR-003-two-command-platform-bootstrap.md) chicken-and-egg):

   ```yaml
   # Stakater Reloader (ADR-015). Opt-in restarts on Secret create/update.
   # No CRDs; Argo-owned. Annotation strategy so selfHeal does not revert reloads.
   - name: platform-reloader
     enabled: "true"
     autoSync: "true"
     sourceKind: helm
     chartRepo: https://stakater.github.io/stakater-charts
     chart: reloader
     chartVersion: "2.2.18"
     valuesPath: argocd/platform/reloader
     valueFile: values.yaml
     namespace: reloader
     wave: "-5"
   ```

   The wave `-5` is for readability and for any future Progressive Syncs.
   Per Context, it does not guarantee ordering today. Decision 4 covers that.

2. **Values (`argocd/platform/reloader/values.yaml`):**

   ```yaml
   reloader:
     autoReloadAll: false          # opt-in only; no reloader.stakater.com/auto everywhere
     reloadOnCreate: true          # homepage-oidc is *created* on the 2nd apply
     reloadOnDelete: false
     syncAfterRestart: true        # see Decision 4
     reloadStrategy: annotations   # GitOps-safe; see Decision 5
     ignoreConfigMaps: false       # Backstage ConfigMap backstage-kubernetes (ADR-021)
     watchGlobally: false
     namespaces: ["homepage", "platform-apps"]  # Role+RoleBinding per ns, no ClusterRole
     readOnlyRootFileSystem: true
     deployment:
       resources:
         requests: { cpu: 10m, memory: 64Mi }
         limits:   { memory: 128Mi }
   ```

   Opt-in is the only mode. A workload is reloaded only if its own manifest
   names the Secret or ConfigMap. `autoReloadAll`, `reloader.stakater.com/auto`
   and `search`/`match` are not used.

3. **Homepage opts in by name.** On the `Deployment` metadata (not the pod
   template) in `argocd/apps/homepage/deployment.yaml`:

   ```yaml
   metadata:
     annotations:
       secret.reloader.stakater.com/reload: "homepage-oidc"
   ```

   Until Reloader runs, the annotation does nothing, so the two changes can
   land in either order. `homepage-auth` (SopsSecret) is **not** listed for
   now. Rotation of the cookie secret stays a manual restart. Adding it later
   is a one-word change.

4. **Missed events: `syncAfterRestart: true`.** Neither Argo ordering
   (Context) nor the operator's timing guarantees that Reloader is running
   when the second apply creates `homepage-oidc`. A fast operator can run
   apply #2 while Reloader is still pulling its image. In that case, a plain
   `reloadOnCreate` drops the event, and Homepage keeps its empty OIDC
   client config, so sign-in cannot complete. With
   `syncAfterRestart`, Reloader treats the Secrets that exist at startup as
   created and reloads the opted-in workloads that reference them. The cost is
   that Homepage may roll once whenever the Reloader pod restarts. Homepage is
   stateless with 1 replica, so that is acceptable. The missed-event path
   was verified on k3d on 2026-10-19 (Acceptance 4): with Reloader scaled to 0
   and the Secret created, nothing rolled for 30 s; after Reloader was scaled
   to 1 it detected the change within about 2 s and rolled Homepage. A
   further Reloader restart with an unchanged Secret **also rolls Homepage**
   (Acceptance 4b, verified): every Reloader start re-reads existing Secrets
   as created. This is accepted as the price of not losing the event
   (Consequences).

5. **Argo `selfHeal` interaction.**
   - `reloadStrategy: annotations` (not `env-vars`). The `env-vars` strategy
     adds a container env entry, which Argo flags as OutOfSync and auto-sync
     reverts. Annotations change only
     `spec.template.metadata.annotations["reloader.stakater.com/last-reloaded-from"]`.
   - A **narrow** `ignoreDifferences` for that one key on
     `apps/Deployment`, `apps/StatefulSet` and `apps/DaemonSet`, rendered
     by the ApplicationSet `templatePatch` for **every** generated
     Application. The key is written only by Reloader, so ignoring it
     everywhere is harmless and covers future consumers without per-app
     flags:

     ```yaml
     ignoreDifferences:
       - group: apps
         kind: Deployment
         jsonPointers:
           - /spec/template/metadata/annotations/reloader.stakater.com~1last-reloaded-from
       # same for StatefulSet, DaemonSet
     ```

     Implementation must merge this with the existing
     `platform-cnpg-cluster-helm` `ignoreDifferences` block into **one**
     list. Two `ignoreDifferences:` keys in the patch would be a YAML
     duplicate-key error. Validate it with
     `scripts/check-homepage-appset.sh` / the CI render harness (Go
     `text/template` + sprig, `missingkey=error`). Verified 2026-10-19 with
     the Code Checker render harness: the ApplicationSet renders all 16
     apps; existing apps only gain the 3 Reloader `ignoreDifferences` rules
     (Deployment, StatefulSet, DaemonSet), and the
     `platform-cnpg-cluster-helm` rule is intact (Acceptance 6).
   - `RespectIgnoreDifferences=true` is **not** added up front. Homepage is a
     directory app synced with client-side apply. A key that was never in Git
     or in `last-applied-configuration` is not removed by a three-way apply.
     Add `RespectIgnoreDifferences=true` to the generated `syncOptions` only
     if k3d shows a later sync stripping the annotation (Acceptance 5).
     Verified on k3d on 2026-10-19 (Acceptance 3): after a hard refresh and
     a forced sync under `selfHeal`, `app-homepage` stayed Synced/Healthy,
     the annotation stayed and the pod UID did not change, so
     `RespectIgnoreDifferences=true` is not needed.
   - Rejected for now: the cluster-wide alternative, a
     `resource.customizations.ignoreDifferences.apps_*` key in `argocd-cm`
     (Terraform `argocd.tf` Helm values). It works, but it hides app-level
     drift rules in Terraform instead of next to the ApplicationSet.

6. **RBAC scope: namespace-scoped (`watchGlobally: false`,
   `namespaces: [homepage, platform-apps]`).** The chart then creates a Role and RoleBinding in
   each listed namespace (plus its own) and **no ClusterRole**. Verified
   2026-10-19 by Code Checker on the rendered manifests (homepage + `reloader`);
   2026-10-25 `helm template` chart 2.2.18 with these values: Roles in
   `homepage`, `platform-apps` and `reloader`, `--namespaces=homepage,platform-apps,reloader`,
   no ClusterRole. Reloader does not need to live in those consumer namespaces.

   | | Scoped (chosen) | `watchGlobally: true` |
   | --- | --- | --- |
   | Secret/ConfigMap read | `homepage` + `platform-apps` (+ `reloader`) | every Secret/ConfigMap in the cluster |
   | Patch workloads | those namespaces only | all namespaces |
   | New consumer | add namespace to `namespaces` (1-line PR) | annotation only |
   | Failure mode | sync error if a listed ns does not exist | none |

   Reloader holds `list/watch` on Secrets **and** ConfigMaps in each listed
   namespace (`ignoreConfigMaps: false`; Homepage still needs Secret watches, so
   `ignoreSecrets` stays false). Chart 2.2.18 can drop one of those two
   resource kinds from the Role (`ignoreSecrets` **or** `ignoreConfigMaps`, not
   both). Dropping Secrets would break Homepage OIDC reloads. Dropping ConfigMaps
   would skip `backstage-kubernetes`. Do not use `watchGlobally: true`. Global
   scope would turn Reloader into a cluster-wide Secret reader. The cost of
   scoping is one line per new consumer. A listed namespace that is missing
   makes the Reloader app fail to sync. Keep `namespaces` in step with what is
   actually enabled. `namespaceSelector` / `ignoreNamespaces` apply only in
   global mode and are not used.

   **ADR-019 exception (owner, 2026-10-25, confirmed 2026-10-26):** Reloader
   is the only Role in the shared namespace `platform-apps` allowed Secret
   read. Bound to Reloader's SA (not Backstage's). **Agreed set:**
   `get`/`list`/`watch` on Secrets and ConfigMaps; `update`/`patch` on
   Deployments, DaemonSets, StatefulSets; `create`/`delete` on Jobs; local
   SA scope in `platform-apps` only (no ClusterRole). Reloader itself stays
   in `reloader`. The reason is so Backstage restarts when
   `backstage-kubernetes` / `backstage-clusters` / OIDC or GitHub Secrets
   appear or rotate. The Backstage ServiceAccount still has no Secret-reading
   Role. The Homepage Reloader Role is the original ADR-015 watch, not this
   shared-namespace exception.

   **Chart 2.2.18 cannot emit that agreed Role from values.** Scoped Roles
   come from `reloader-namespaced-rules` (`templates/_helpers.tpl`), which
   always grants, in each listed namespace:

   | Resource | Verbs |
   | --- | --- |
   | secrets, configmaps | list, get, watch |
   | deployments, daemonsets, statefulsets | list, get, update, patch |
   | cronjobs | list, get |
   | jobs | create, delete, list, get |
   | events | create, patch |

   `ignoreJobs` / `ignoreCronJobs` omit Job/CronJob **ClusterRole** rules and
   set `--ignored-workload-types`; they do **not** change the namespaced
   Role. There is no `extraRules` / verb overlay. Reloader v1.4.22
   (`internal/pkg/callbacks/rolling_upgrade.go`, `handler/upgrade.go`)
   `Get`/`List`s workloads before `Update`/`Patch`, `Get`/`List`s CronJobs
   and Jobs, `Create`/`Delete`s Jobs, and `recorder.Event` (create/patch
   Events).    Official docs:
   https://docs.stakater.com/reloader/1.4/reference/rbac.html
   (same verbs; they note ignore* only for the ClusterRole path).

   **Closed 2026-10-26.** Earlier the owner said of the Reloader exception:
   «Так, робимо виключення для reloader». A later ask to «Звужувати до
   узгодженого» is superseded: chart 2.2.18 has no values knob for that.
   Asked whether to accept the rendered Role (extra `list`/`get` on
   workloads, CronJobs, Jobs; `create`/`patch` Events; the same Role also
   in `homepage` and `reloader`) and to run provision with
   `backstage_remote_reader_enabled` (new cert), the owner: «Даю дозвіл на
   всі три питання». The exception **is** the chart Role, in those three
   namespaces. No custom overlay. Reloader Role hardening (narrower
   verbs than the chart) is **deferred** (owner, 2026-10-27: «Потім»).

7. **Pinned and small.** Chart `2.2.18` / image `v1.4.22` (chart default
   tag). One replica, `enableHA: false`, requests `10m` / `64Mi`, memory
   limit `128Mi`. Measured on k3d on 2026-10-19 (Acceptance 7): `0m` CPU and
   `7Mi` memory with one watched namespace, well inside the requests, so the
   numbers stay. The `3.x` / `v2`
   line is evaluated in a separate bump PR after it leaves beta.

8. **OIDC / Pocket ID: not applicable.** Reloader has no UI, no Ingress and
   no user-facing auth (AGENTS.md "Consider OIDC up front": evaluated, N/A).
   **SopsSecret: not applicable.** Reloader needs no credentials. It uses its
   in-cluster ServiceAccount only.

9. **Placement.** This ADR and the Reloader implementation land in PR #42,
   together with the ADR-013 change that needs them.

## Alternatives Considered

### Terraform `kubernetes_annotations` with a Secret hash, plus `ignoreDifferences`

- Pros: No new component. The second apply that creates `homepage-oidc` also
  stamps a hash on the pod template and the rollout happens in the same run.
- Cons: Terraform and Argo co-own one Deployment. That is against ADR-002
  (Argo owns app objects) and the "no day-2 apps as Terraform objects" rule.
  It also needs an `ignoreDifferences` exception for a Terraform-written
  field, and a `kubernetes_annotations` resource on an object Terraform did
  not create, which fails if Argo has not synced the Deployment yet.
- Rejected.

### Manual `kubectl rollout restart deploy/homepage` after the second apply

- Pros: Nothing to install.
- Cons: A step that is easy to forget, and the failure is easy to miss:
  Homepage stays Ready and keeps showing a sign-in page, but sign-in cannot
  complete until the pod restarts. It also has to be repeated on every DR
  rebuild and every rotation.
- Rejected. Kept only as break-glass (Consequences).

### Mount `homepage-oidc` as a volume instead of env

- Pros: Kubelet refreshes Secret volume contents in place (not `subPath`)
  without a restart.
- Cons: Homepage v2.4.0 has no `_FILE` support for the auth variables
  (Context). A shell wrapper that `cat`s the files into env before
  `node server.js` still reads them once at start, so a restart is still
  needed. It also replaces the image command, which the official manifests
  do not do.
- Rejected: it does not solve the problem for this app.

### Reloader in global mode (`watchGlobally: true`)

- Pros: Any namespace opts in with an annotation alone.
- Cons: ClusterRole with Secret `list/watch` and workload `patch`
  everywhere.
- Rejected for now (Decision 6). Revisit if more than ~3 namespaces opt in.

### Reloader installed by Terraform (`helm_release`)

- Pros: Running from the first apply, before Argo apps, so there are no missed
  events and `syncAfterRestart` is unnecessary.
- Cons: ADR-003 keeps Terraform for platform pieces that bootstrap needs.
  Reloader is not one of them. It has no CRDs and nothing depends on it at
  plan time. That adds Terraform surface the repo is trying to shrink.
- Rejected: Argo with `syncAfterRestart` covers the timing gap.

## Consequences

- One small controller in the cluster (`reloader` namespace, chart
  `2.2.18`), owned by Argo, which Renovate or a manual bump PR must keep
  current.
- **Reusable.** Any other workload can opt in with
  `secret.reloader.stakater.com/reload: "<name>"` and/or
  `configmap.reloader.stakater.com/reload: "<name>"` and by adding its
  namespace to `reloader.namespaces`. ConfigMaps are watched
  (`ignoreConfigMaps: false`).
  Nothing else changes in Argo, because the `ignoreDifferences` rule is
  global. Likely next candidates are other apps
  that get Terraform-seeded Pocket ID client Secrets, and SopsSecret
  rotations.
- After a reload, the live pod template carries
  `reloader.stakater.com/last-reloaded-from`, which is not in Git. Argo
  ignores it (Decision 5). `argocd app diff` stays clean.
- The window from ADR-013 in which Homepage serves only a sign-in page that
  cannot complete now ends automatically when apply #2 creates
  `homepage-oidc` and Reloader rolls the pod. It is no longer "until someone
  restarts the pod". Login stays on throughout; there is no unauthenticated
  window to close.
- **Every Reloader start rolls its consumers.** With `syncAfterRestart`,
  a Reloader start after a missed event rolls Homepage once (Acceptance 4),
  and so does every later Reloader start with an unchanged Secret
  (Acceptance 4b, verified on k3d): a pod restart, a chart or image bump,
  a node drain or a reschedule all roll Homepage too. For one stateless
  Homepage replica this is one pod replacement and is accepted. Every
  future consumer added to `reloader.namespaces` inherits the same
  behaviour, so before opting in a workload that is stateful or expensive
  to restart, re-evaluate `syncAfterRestart` (for example, turn it off once
  Reloader is reliably running before the Secrets it watches appear).
- Scoped RBAC: a namespace listed in `reloader.namespaces` that does not
  exist makes `platform-reloader` fail to sync. Removing a consumer means
  removing its namespace from the list.
- **Break-glass:** if Reloader is unavailable,
  `kubectl --context <ctx> -n homepage rollout restart deploy/homepage`
  after apply #2 gives the same result.
- ConfigMaps are watched (`ignoreConfigMaps: false`). Homepage still does
  not list `homepage-public` on its Deployment, so those edits still need a
  manual restart (and the Homepage ConfigMap files are mounted with
  `subPath`, so kubelet does not refresh them either). Backstage lists
  `backstage-kubernetes` by name.
- **Rollout order (decided 2026-10-19, the owner): Terraform apply before
  merge, no `syncPolicy.retry`.** After merge, `app-homepage`
  (`createNamespace: false`) and the Reloader Role in `homepage` need the
  `homepage` namespace, which Terraform creates. On an existing cluster the
  operator runs `terraform apply` (namespace, `homepage-public`, Ingress)
  **before** merging the PR that enables Homepage, so the first Argo sync
  finds the namespace. The generated Applications keep no `retry`, and Git
  does not change. Rejected: `syncPolicy.retry` for all generated apps, and
  retry behind a `features.yaml` flag. Both work, but they add a sync-policy
  change to every app (or a flag to remember) for a one-time ordering step.
  - The cost is a manual step that is easy to skip. If the PR is merged
    first, `app-homepage` and `platform-reloader` fail to sync because the
    namespace is missing. Recovery: run `terraform apply`, then sync both
    apps by hand. Automated sync may not retry a failed sync for the same
    revision, so do not wait for it.
  - Fresh cluster (bootstrap, DR rebuild): `kubernetes_manifest.argocd_root`
    (`terraform/argocd.tf`) depends only on `helm_release.argocd` and
    `kubernetes_secret_v1.argocd_repo_homelab`, with no dependency on
    `terraform/homepage.tf` (checked 2026-10-19 by Code Checker and Coder;
    `examples/disaster-recovery/` and `examples/complete` use the same module). This was
    first read as a real race, but see the next point.
  - **Decided 2026-10-20 (owner): no `depends_on` on the root app.**
    A fresh k3d run on 2026-10-20 (Coder) showed that greenfield is always
    two applies: `kubernetes_manifest.argocd_root` needs the Argo CD
    `Application` CRD at plan time, so the first apply runs with
    `argocd_root_app_enabled = false` (see `examples/complete/README.md`,
    `just provision`). The `homepage` namespace and `homepage-public` are
    created in that first apply, before the root app exists. Once the root
    app exists, Terraform ordering no longer matters, because Argo syncs
    from Git on its own; that case is covered by the "Terraform apply before
    merge" rule above. An explicit `depends_on` would only help for a
    narrow `-target` apply that creates the root app without Homepage —
    too narrow to justify coupling the root app to one app's resources.
    The briefly added `depends_on` (`99c536a`) was reverted. If that
    narrow case happens, the recovery above applies.
  - Homepage has no Terraform disable toggle. To stop Reloader watching
    `homepage`, turn Reloader off or change its `namespaces` in Git
    (Decision 6) together with disabling `app-homepage`.

## Acceptance

Run on the local k3d cluster (`examples/complete/`, `just k3d-up`) **on
The owner's own machines only** (for example `homelab-cursor-agent-prod-0`),
**never on cloud agents**. Every `kubectl` names its cluster
(`--context` / `--kubeconfig`). The git generator reads `HEAD`, so the branch
versions of the ApplicationSet / `features.yaml` are rendered with the
harness and applied manually (or `argocd app create` from the branch) as in
ADR-013.

1. `platform-reloader` is Synced/Healthy. The pod is Running.
   `kubectl get clusterrole | grep -i reloader` finds **nothing**. There are
   Roles in `homepage`, `platform-apps` and `reloader`. Pod args include
   `--reload-on-create=true`, `--reload-strategy=annotations` and
   `--sync-after-restart=true`. Result 2026-10-19 (rendered manifests, Code
   Checker): no ClusterRole, only Roles, `--namespaces=homepage,reloader`.
   Result 2026-10-25 (`helm template` 2.2.18): same, plus `platform-apps`,
   `--namespaces=homepage,platform-apps,reloader`.
2. Homepage is running **without** `homepage-oidc`. Record the pod name/uid.
   Create the Secret with test values:
   `kubectl -n homepage create secret generic homepage-oidc --from-literal=client_id=test --from-literal=client_secret=test`.
   Within about 60 s a **new** Homepage pod is Running without manual action,
   the Reloader log shows the reload, and the Deployment pod template has
   `reloader.stakater.com/last-reloaded-from`.
   - **Primary check: `GET /api/auth/providers`.** Before the restart it
     returns **500** (or an empty provider list); after the restart it
     returns **200** listing `homepage-oidc`. This is the clearest
     before/after signal. A 307 on `/` is **not** evidence: Homepage
     returns 307 to `/auth/signin` both with and without `homepage-oidc`
     (Context). `printenv` alone also shows the difference less clearly,
     because it checks the env, not whether Homepage built an OIDC provider.
   - **Supporting env checks on the new pod:**
     `kubectl -n homepage exec deploy/homepage -- printenv HOMEPAGE_OIDC_CLIENT_ID`
     prints `test` (it printed nothing on the old pod), and
     `kubectl -n homepage exec deploy/homepage -- sh -c 'test -n "$HOMEPAGE_OIDC_CLIENT_SECRET" && echo set'`
     prints `set` (the value is never printed). The image has busybox
     `/bin/sh` (no bash), so `sh -c` / `test -n` works.
   - **Deferred to prod acceptance:** the `Location` of the sign-in redirect
     (Pocket ID authorize URL with the Homepage `client_id`) and a real
     login. On k3d, `homepage-oidc` holds a stub client and there is no
     Pocket ID, so POST signin returns `error=OAuthSignin` (issuer
     discovery fails) and never reaches Pocket ID.

   Result 2026-10-19 (Coder, k3d, Homepage v2.4.0, Reloader 2.2.18): image
   has busybox `/bin/sh`, `wget`, `nc` and `node`, no bash. Without a
   restart (Reloader scaled to 0, Secret created, pod UID unchanged, env
   empty): `/auth/signin` 200 "Authentication error / Auth is disabled or
   misconfigured" with `providers: {}`, `/api/auth/providers` and
   `/api/auth/signin/homepage-oidc` 500, pod log `OIDC auth is enabled but
   required settings are missing`, no redirect to Pocket ID. After the pod
   restart: `HOMEPAGE_OIDC_CLIENT_ID=test`, client secret present
   (`test -n`), `/api/auth/providers` 200 listing `homepage-oidc`; POST
   signin `error=OAuthSignin` as described above. The automatic
   Reloader-triggered rollout within ~60 s and the
   `last-reloaded-from` annotation were verified in the follow-up run
   below.

   Result 2026-10-19 (Coder, `k3d-homelab-sandbox`, PR #42 at `615bcf7`,
   times Europe/Lisbon): Reloader at 1 replica, `/api/auth/providers` 500.
   Secret created at 21:10:11; in the same second the Reloader log showed
   `Changes detected in 'homepage-oidc' ... updated 'homepage'`, the pod
   was replaced (`515a80ce…` to `fb7bda63…`) and the pod template got
   `last-reloaded-from` for `homepage-oidc`. Once the new pod was Ready,
   `/api/auth/providers` returned 200 listing `homepage-oidc`. The reload
   was immediate, but the new pod became Ready only at 21:12:00 (about
   110 s, image already on the node). A repeat at 21:18 was Ready in 19 s
   (21:18:46), so the 110 s was a one-off k3d kubelet delay, not Reloader.
   Prod acceptance still records the Ready time.
3. After step 2, and again after a forced `argocd app sync app-homepage`
   (or a no-op Git change), `app-homepage` stays **Synced/Healthy**, the
   annotation is still present, and no second rollout happens.
   Result 2026-10-19 (Coder, k3d): after a hard refresh, `app-homepage`
   with `selfHeal` stayed Synced/Healthy, pod UID unchanged (`fb7bda63…`),
   annotation present. Forced sync (via the Application `operation`, the
   `argocd` CLI was not logged in): `Succeeded` at revision `bc38eeb`,
   Synced/Healthy, pod UID unchanged (`208320f8…`), no new ReplicaSet,
   annotation present with the same `observedAt`. Step 5 is not needed.
4. Missed-event path: delete `homepage-oidc` and restart Homepage (back to an
   empty `HOMEPAGE_OIDC_CLIENT_ID`). Disable auto-sync on `platform-reloader`,
   scale it to 0, create the Secret, then scale it to 1. Homepage rolls once
   (`syncAfterRestart`) and the new pod passes the client-config check from
   step 2. Then delete the Reloader pod once more and record
   whether Homepage rolls again with an unchanged Secret. Write the result
   into Consequences.
   Result 2026-10-19 (Coder, k3d): Reloader at 0, Secret created at
   21:13:17, pod UID unchanged after 30 s (`4653272c…`). Reloader scaled
   to 1 at 21:13:48, `Changes detected` at 21:13:50, pod replaced
   (`e21d357e…`). `syncAfterRestart` works.
   4b (Coder, k3d): Reloader pod deleted with `homepage-oidc` unchanged.
   The new Reloader logged `Changes detected in 'homepage-oidc'` at start
   and Homepage rolled again (`208320f8…` to `df957869…`). Recorded in
   Consequences.
5. If step 3 shows Argo stripping the annotation on sync, add
   `RespectIgnoreDifferences=true` and repeat step 3.
6. The ApplicationSet render harness / CI job passes for all apps. Only
   `ignoreDifferences` is added. The `platform-cnpg-cluster-helm` rules are
   unchanged. Result 2026-10-19 (Code Checker harness): all 16 apps render;
   existing apps only gain the 3 Reloader `ignoreDifferences` rules; the
   CNPG rule is intact. The GitHub-hosted CI job has not run (jobs fail
   before getting a runner, cause not yet confirmed).
7. Reloader `kubectl top pod` stays under the requests/limits from
   Decision 7. Adjust the numbers in the ADR if not.
   Result 2026-10-19 (Coder, k3d, metrics-server present): `0m` CPU and
   `7Mi` memory against requests `10m` / `64Mi`, limit `128Mi`.

Prod/DR acceptance (after merge, with the operator's approval) is the same as
step 2 with the real second apply (`pocketid_oidc_enabled = true`). With no
manual restart, the new Homepage pod has a non-empty OIDC client id,
`GET /api/auth/providers` returns 200 listing `homepage-oidc`, starting
sign-in returns a redirect whose `Location` is the Pocket ID authorize URL
with the Homepage client's `client_id` (the value in `homepage-oidc`), and a
user in `homepage-users` completes the login (ADR-013 Acceptance 3). A 307 to
`/auth/signin` alone is not evidence that OIDC works.
