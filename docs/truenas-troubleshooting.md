# Troubleshooting TrueNAS apps with `midclt`

This NAS runs Plex/qBittorrent/Transmission/etc. as TrueNAS SCALE "apps" (Docker Compose
stacks managed by `middlewared`). `midclt` (see `AGENTS.md` for auth basics) is a JSON-RPC
client, not a shell — there is no direct `ssh`/`docker` access from this repo's environment.
Everything below works purely through `midclt call <method> <args...>`.

> Auth setup, `--plain --insecure`, and general gotchas are covered in `AGENTS.md` → **TrueNAS
> (`midclt`)**. This doc goes one level deeper: diagnosing a *stuck or failing app*.

## 1. List apps and their state

```bash
set -a && source .env && set +a

midclt -u "$TRUENAS_API_URL" -U "$TRUENAS_USERNAME" -K "$TRUENAS_API_KEY" \
  --plain --insecure \
  call app.query '[]' '{"select":["name","state","active_workloads"]}'
```

`state` is one of `RUNNING`, `STOPPED`, `STOPPING`, `DEPLOYING`, `CRASHED`. `DEPLOYING` that
never resolves is the most common "stuck" symptom — look at `active_workloads.container_details`
for each container's Docker-level `state` (`created`, `running`, `exited`, ...). A container
permanently stuck in `created` means Docker never actually started it — the `docker compose up`
failed before it got that far.

## 2. Inspect one app in detail

```bash
# Full app record (metadata, containers, networks, volumes)
midclt -u "$TRUENAS_API_URL" -U "$TRUENAS_USERNAME" -K "$TRUENAS_API_KEY" \
  --plain --insecure \
  call app.query '[["name","=","plex"]]' '{}'

# Just the editable config values (what you'd see/edit in the UI)
midclt -u "$TRUENAS_API_URL" -U "$TRUENAS_USERNAME" -K "$TRUENAS_API_KEY" \
  --plain --insecure \
  call app.config '"plex"'
```

## 3. Find the failing job and its timeline

App start/stop/update/redeploy actions run as middleware **jobs**. `core.get_jobs` is the
fastest way to see what happened and when — filter by method name (regex) and sort by id:

```bash
midclt -u "$TRUENAS_API_URL" -U "$TRUENAS_USERNAME" -K "$TRUENAS_API_KEY" \
  --plain --insecure \
  call core.get_jobs '[["method","~","^app\\."]]' '{"order_by":["-id"],"limit":25}'
```

Each job record has `method`, `arguments`, `state` (`SUCCESS`/`FAILED`/`RUNNING`), `time_started`,
and on failure an `error` + full Python `exception` traceback. In practice the `error` for a
failed app `up` action is almost always this generic wrapper — **it does not contain the real
Docker error**:

```
[EFAULT] Failed 'up' action for '<app>' app. Please check /var/log/app_lifecycle.log for more details
```

Build a timeline (compare `time_started` across jobs) to find the **last successful** job
before things broke, and what config/version changed around the first failure. That tells you
what to look at, even before reading the log.

## 4. Read the real error from `/var/log/app_lifecycle.log`

The generic `[EFAULT] Failed 'up' action...` message always points at this log, but `midclt`
has no `app logs` or `docker logs` RPC method, and `filesystem.get` can't be called directly —
it's a **downloadable job**: it streams file contents through a pipe instead of returning them
in the JSON-RPC response, so a bare `call filesystem.get ...` fails with `Pipe 'output' is not
open`.

The working pattern is `core.download`, which wraps a downloadable-job method and hands back a
one-time HTTP(S) URL to fetch its output:

```bash
set -a && source .env && set +a

# 1. Ask core.download to run filesystem.get and buffer the result for download.
#    Returns [job_id, "/_download/<job_id>?auth_token=..."]
midclt -u "$TRUENAS_API_URL" -U "$TRUENAS_USERNAME" -K "$TRUENAS_API_KEY" \
  --plain --insecure \
  call core.download '"filesystem.get"' '["/var/log/app_lifecycle.log"]' '"app_lifecycle.log"' 'true'

# 2. Fetch it over plain HTTPS from the TrueNAS host (path from step 1's output).
HOST=$(echo "$TRUENAS_API_URL" | sed -E 's#^wss?://##; s#/.*$##')
curl -ks "https://$HOST/_download/<job_id>?auth_token=<token>" -o app_lifecycle.log
```

Notes:
- `buffered = true` (the 4th arg) is important for small files — it waits for the job to
  finish and buffers the output, so the download URL stays valid for up to an hour. Without it,
  the job blocks until you start the download or 60s elapses, which is fragile over a scripted
  call.
- This same two-step (`core.download` wrapping a job method, then `curl` the returned URL)
  works for **any** downloadable job, not just `filesystem.get` — e.g. `config.save` for a
  system config backup.
- The auth token in the URL is single-use and short-lived; re-run step 1 if it expires before
  you download.
- `app_lifecycle.log` accumulates entries for **every** app on the box, prefixed with a
  timestamp — grep/`Read` for the app name and the time window from step 3's job timeline.

## 5. Other useful read-only checks

```bash
# Is the Docker daemon itself healthy?
midclt -u "$TRUENAS_API_URL" -U "$TRUENAS_USERNAME" -K "$TRUENAS_API_KEY" \
  --plain --insecure call docker.status

# Free space in the apps storage pool (rules out "disk full")
midclt -u "$TRUENAS_API_URL" -U "$TRUENAS_USERNAME" -K "$TRUENAS_API_KEY" \
  --plain --insecure call app.available_space

# Does a bind-mount path actually exist / is its dataset mounted?
midclt -u "$TRUENAS_API_URL" -U "$TRUENAS_USERNAME" -K "$TRUENAS_API_KEY" \
  --plain --insecure call filesystem.stat '"/mnt/main/plex-media/media"'
midclt -u "$TRUENAS_API_URL" -U "$TRUENAS_USERNAME" -K "$TRUENAS_API_KEY" \
  --plain --insecure call pool.dataset.query '[["id","=","main/plex-media"]]' '{"select":["id","mountpoint","locked"]}'

# Are there snapshot/rollback versions to fall back to?
midclt -u "$TRUENAS_API_URL" -U "$TRUENAS_USERNAME" -K "$TRUENAS_API_KEY" \
  --plain --insecure call app.rollback_versions '"plex"'

# Discover every method on a given service (handy when this doc doesn't cover what you need)
midclt -u "$TRUENAS_API_URL" -U "$TRUENAS_USERNAME" -K "$TRUENAS_API_KEY" \
  --plain --insecure call core.get_methods '"app"' '"WS"'
```

## 6. Applying a fix: `app.update`

`app.update` takes the app name and an object with a `values` key containing the **entire**
editable config (not a partial merge) — fetch the current config with `app.config`, edit it in
place, drop the read-only `ix_context` block, and send it back. Because the payload can be large
and contain characters the shell mangles, pipe it via stdin (`midclt` supports `-` as the final
JSON argument) rather than inlining it, and use `-j`/`call -j` to watch the job progress live:

```bash
python3 -c "
import json
cfg = json.load(open('current_config.json'))
cfg.pop('ix_context', None)
cfg['resources']['limits']['cpus'] = 4          # example fix
json.dump({'values': cfg}, open('payload.json', 'w'))
"

cat payload.json | midclt -u "$TRUENAS_API_URL" -U "$TRUENAS_USERNAME" -K "$TRUENAS_API_KEY" \
  --plain --insecure \
  call -j app.update '"plex"' -
```

This re-runs `docker compose up` with the new config. Watch the live progress text — it stalls
at **"Updating docker resources" / 70%** on the same failure if the fix didn't address the real
cause; it reaches **100% / "Update completed"** on success.

## 7. Known failure patterns seen on this NAS

| Symptom in `app_lifecycle.log` | Cause | Fix |
| --- | --- | --- |
| `range of CPUs is from 0.01 to X.00, as there are only X CPUs available` | App's `resources.limits.cpus` exceeds the host's actual CPU count | Lower `resources.limits.cpus` to ≤ the host's CPU count via `app.update` |
| `error gathering device information while adding custom device "/dev/dri": no such file or directory` | App config references a GPU/render device (`/dev/dri`) that doesn't exist on this host | Remove the device passthrough from the app's `resources`/`devices` config |
| App stuck in `DEPLOYING`, one container permanently in Docker state `created` | The previous `docker compose up` errored out before that container could start (see the two rows above for concrete causes) | Fix the underlying config, then `app.update`/`app.redeploy`/`app.start` to retry |
| Plex claim token stops working | Claim tokens are single-use and expire ~4 minutes after being generated at [plex.tv/claim](https://www.plex.tv/claim) | Generate a fresh token and apply it (via `app.update`) immediately, while the app is healthy and about to (re)start |

## Notes

- `app.update`/`app.redeploy`/`app.start`/`app.stop` are all **jobs** — always check
  `core.get_jobs` (or use `call -j`) rather than assuming the initial RPC response tells the
  whole story.
- Prefer read-only checks (§1–5) before mutating anything — `app.query`, `app.config`,
  `core.get_jobs`, `filesystem.stat`, and `pool.dataset.query` are all safe to run freely.
