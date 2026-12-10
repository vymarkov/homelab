# Custom ARC `actions-runner` image

Based on `ghcr.io/actions/actions-runner` with Jetify Devbox (root
`devbox.json` / `devbox.lock`), `eget`, and DevPod `v0.6.15`.

## Local build (required before CI workflow)

```bash
docker build -f images/gha-runner/Dockerfile -t k8s-homelab/actions-runner:local .
docker run --rm --entrypoint gha-runner-smoke k8s-homelab/actions-runner:local
```

## Publish

`.github/workflows/build-gha-runner-image.yml` →
`ghcr.io/vymarkov/k8s-homelab/actions-runner:sha-<7>`.

Pin digest in `argocd/platform/gha-runner-scale-set/values.yaml` on **both**
`init-dind-externals` and `runner`.

## Bump base runner

When GitHub deprecates the runner version (ARC auto-update is off):

1. Update `ARG RUNNER_IMAGE` / `FROM` digest (`docker buildx imagetools inspect`).
2. Rebuild, republish, update values digests.
