# ADR-026 GitHub Actions (copy into `.github/workflows/`)

The cloud-agent PAT has `repo` but not `workflow`, so git rejects pushes
that create or update files under `.github/workflows/`. These YAML files
are the intended workflows:

| File | Destination |
| --- | --- |
| `verdaccio-image.yml` | `.github/workflows/verdaccio-image.yml` |
| `verdaccio-npm.yml` | `.github/workflows/verdaccio-npm.yml` |
| `helm-charts-check-verdaccio.patch` | apply onto `.github/workflows/helm-charts.yaml` (wires `scripts/check-verdaccio.sh`) |

After a token with the `workflow` scope is used, move them and delete this
directory.
