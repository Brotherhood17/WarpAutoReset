# WARP Auto-Rotate

A fresh Cloudflare WARP exit IP whenever OpenCode hits its free usage limit - or on demand from a dark Windows dashboard with one big button. Signed updates install themselves silently in the background; the installer only needs to run once.

![Dashboard](docs/preview-dashboard-2.0.8.png)

## What it does

- **Automatic rotation** - a background watcher tails the OpenCode log. When a free-usage limit is logged it fires the pre-registered elevated `WarpRotate` task, WARP reconnects and the next message leaves from a new exit IP. OpenCode stays open.
- **Auto re-roll on same edge** - WARP's free pool often hands back the same (burned) IP. The watcher detects that, re-rolls automatically up to `max_rotate_attempts` times (default 4, max 8), and only stops when the egress IP actually changes.
- **Auto-continue** - after a successful rotation the watcher brings the OpenCode terminal forward and types your prompt (default `continue`), so the model picks up where it left off without a keystroke.
- **On demand** - press `ROTATE NOW` (or F5) on the dashboard, or type `/rotate` inside OpenCode. Rotations are capped at 6 per hour.
- **Dashboard** - speedometer instrument cluster: a big dial whose needle rests on live WARP health (`100%` only when Cloudflare's trace says `warp=on` and WARP is connected; amber `TUNNEL UP - NOT ROUTING`; red `WARP OFF - DIRECT IP`) and revs to the redline while a rotation runs. Tell-tales for WARP client, egress route, watcher and rotate task; total / today / last-rotation odometers; the egress IP inside the dial (auto-fits IPv4 and IPv6); a glowing ROTATE NOW starter button; the trip-log history (`before -> after`, marked `NEW IP`, `SAME EDGE` or `FAILED`); COPY IP; prompt button (`PICK PROMPT` on first use opens a file picker, then `INJECT PROMPT` posts the chosen file straight into the active OpenCode session - see [Prompt injection](#prompt-injection); a drop-in `prompt.txt` also works); DIAGNOSE (copies version/task/WARP/log state for bug reports); FEEDBACK (opens the results thread on GitHub); and a footer with the installed version, update state and CHECK button.
- **Honest toasts** - a Windows notification reports the outcome of every rotation: new IP, still same edge after N tries, or egress unreachable. No silent failures.
- **Signed silent updates** - the watcher checks `releases/latest/download/update.json` at startup and roughly every 12 hours. A newer version is downloaded, verified, backed up, swapped and health-checked by the pre-registered elevated `WarpUpdateApply` task - no UAC prompt, no clicks.
- **Self-healing** - any failure (bad signature, hash mismatch, extra/missing file, swap or health-check error) restores the backup automatically, logs to `update.log` and blocks the failed version locally.
- **Private admin panel** (optional) - the Cloudflare Worker in `admin/worker` collects anonymous telemetry and serves a token-gated dashboard: active installs, versions in the wild, GitHub release download counts with today / 7-day deltas, update health per version, install table, and an interactive world globe ranking the top countries by installs and counted downloads.

## Results and feedback

Tried it? Post your setup and result in [Discussions #1](https://github.com/Brotherhood17/WarpAutoReset/discussions/1) - it doubles as the public feedback and bug thread.

## Requirements

- Windows 10/11
- Cloudflare WARP (the 1.1.1.1 app)
- OpenCode
- Windows PowerShell 5.1 (built in) - no extra runtime needed

## Install

1. Grab [`WarpAutoReset-Install.bat`](https://warp-autoreset-admin.warp-autoreset-admin.workers.dev/dl/WarpAutoReset-Install.bat) from the latest release (or the `dist` folder).
2. Double-click it. A console flashes briefly, then the setup window opens.
3. Approve the Windows admin prompt once.
4. Watch the six real steps finish, then press **Open Dashboard**.

From then on everything - rotation and updates - runs without admin prompts. Re-running the installer later upgrades in place; from 2.0.0 onward future versions arrive by signed auto-update.

## How updates are trusted

- Releases are signed offline with an RSA-4096 key. Only the public key ships in the client (`warp-update-lib.ps1`); the private key never leaves the build machine and is never committed.
- The signed canonical string covers: schema, version, min_version, task_spec_version, issued, package sha256, size, package url, telemetry url, notes and every file's path/sha256/size.
- The elevated applier re-fetches the manifest itself (it never trusts a manifest handed to it by the unprivileged watcher), verifies the signature, downloads the zip, checks the zip hash/size, verifies every file hash, rejects extra or missing files, and requires `VERSION` to match the manifest.
- Installed files live in `%ProgramData%\WarpAutoReset`, writable only by Administrators and SYSTEM. `WarpRotate` and `WarpUpdateApply` only ever run protected scripts from that folder.
- After the swap the applier restarts the watcher, waits for it to come up (60 s health check) and otherwise rolls back to the backup in `rollback/`.
- Every file copy is retried, and `warp.ico` is never part of the update payload (the installer writes it): a dashboard left open holding the old icon can no longer fail an update.
- Versions only move forward: an equal or older manifest is ignored; a version below `min_version` triggers a manual-update state instead.

Release assets: `update.json` (signed manifest) and `WarpAutoReset-<version>.zip` (runtime: scripts + `VERSION`; the icon ships in the installer).

## Anonymous stats

To make the admin view possible the client sends a small JSON heartbeat to the admin endpoint at startup/update checks:

`{ id, ver, os, event, target, result, ts }`

- `id` is a random GUID generated once per machine and stored in `%LOCALAPPDATA%\WarpAutoReset\install-id`. Delete that file to reset it.
- `ver` is the installed version, `os` the Windows version string, `event` one of `heartbeat`, `update_ok`, `update_fail`, `target` the version involved, `result` the update outcome or error summary.
- The server also keeps the two-letter country code Cloudflare resolves for the connection (never the IP address itself). It stores an install row (first/last seen, version, OS, country, last event), an event log and a download-hits log.
- Release downloads through the worker's `/dl/` links (the installer link above and the `package_url` in each signed manifest) are counted by version, asset kind and country; direct grabs from the GitHub releases page are not.
- No file contents, no log lines, no IP address, no username or hostname are stored.
- If the endpoint is unreachable, events are queued in `%LOCALAPPDATA%\WarpAutoReset\telemetry-queue.jsonl` (capped at 40) and flushed on the next successful call.

## Auto-continue

After a successful rotation the watcher finds the terminal window whose title matches `window_title`, brings it to the front and types `continue_prompt` + Enter. Defaults:

```json
{
  "auto_continue": true,
  "continue_prompt": "continue",
  "window_title": "(?i)^(OC\\b|OpenCode\\b)",
  "max_rotate_attempts": 4
}
```

The file is `%LOCALAPPDATA%\WarpAutoReset\settings.json` and is created on first run. Set `auto_continue` to `false` to disable it, change the prompt, or point `window_title` at your terminal's title (PowerShell/.NET regex). `max_rotate_attempts` controls how many times a `SAME EDGE` result is retried automatically (1-8, default 4). Keep the OpenCode tab active in its terminal; a minimized window is restored. Integrated editor terminals do not expose a per-tab title, so a standalone terminal window works best.

## Prompt injection

The dashboard footer has a prompt button that posts a text file straight into the active OpenCode session through the local OpenCode v2 service API (`POST /api/session/{id}/prompt`) - no keyboard input, no clipboard, no input box, no focus change. There are three ways to give it a file, no JSON editing required:

- **Pick it in the app** - the first time it reads `PICK PROMPT`. Click it, choose any UTF-8 text file, and the dashboard saves the path and sends it immediately. From then on the button reads `INJECT PROMPT`; right-click it for `Change prompt file...` or `Clear prompt file`.
- **Drop-in file** - save your prompt as `%LOCALAPPDATA%\WarpAutoReset\prompt.txt`. The button picks it up automatically, including as a fallback when a configured path later disappears.
- **Settings** - set `inject_prompt_path` in `%LOCALAPPDATA%\WarpAutoReset\settings.json` (the picker writes and clears this key for you):

```json
{
  "inject_prompt_path": "C:\\Users\\you\\Downloads\\prompt.txt",
  "inject_session_id": "ses_..."
}
```

- One click posts the whole file as the next user message. The file is read as UTF-8 on every click and sent verbatim, so edits apply immediately; when no file is configured or the configured path is missing (and there is no `prompt.txt`), the button returns to `PICK PROMPT`.
- Target session: the OpenCode window title (`window_title` regex) supplies the tab title after `|` (for example `OC | Greeting` -> `Greeting`); the dashboard matches it against the newest sessions reported by the service, and falls back to the newest session if nothing matches. Set `inject_session_id` to pin one session explicitly.
- Requires OpenCode v2 with its background service running (`%USERPROFILE%\.local\state\opencode\service.json`; the dashboard only talks to loopback URLs and never logs the service password). While sending the button reads `INJECTING...`, then `INJECTED` (or `NO OPENCODE` when the service is unreachable / `FAILED`).
- The prompt appears in the conversation as a normal user turn once sent; only the typing and pasting are skipped. Works with OpenCode v2.6+ (older versions without `/api/session/{id}/prompt` return `FAILED`).

## Dashboard preview

![Setup](docs/preview-installer.png)

## Status console

- `WarpAutoReset-Status.bat` - one-shot snapshot
- `WarpAutoReset-Status.bat -Watch` - live refresh
- `WarpAutoReset-Status.bat -Json` - machine-readable snapshot

## Uninstall

```
WarpAutoReset-Install.bat -Uninstall
```

Approve the admin prompt. Removes the three scheduled tasks (`WarpRotate`, `WarpAutoReset`, `WarpUpdateApply`), the watcher, the runtime folder, per-user state, the `/rotate` command and the Start Menu shortcut. WARP itself is untouched.

Preview the setup window without installing: `WarpAutoReset-Install.bat -Preview`.

## Repository layout

```
src/                  runtime scripts + installer source (ASCII-only .ps1 for PS 5.1)
  warp-autoreset.ps1    watcher: log tail, rotation trigger, update check, heartbeat
  warp-continue.ps1     auto-continue + OpenCode window lookup (also used by INJECT PROMPT)
  warp-rotate.ps1       elevated rotation worker (WARP disconnect/connect/verify)
  request-rotate.ps1    user-level trigger that fires WarpRotate
  warp-status.ps1       console dashboard / JSON snapshot
  warp-dashboard.ps1    WPF dashboard
  warp-update-lib.ps1   signature verify, manifest fetch, state, telemetry helpers
  warp-update-apply.ps1 elevated applier: verify, backup, swap, health check, rollback
  warp-update-finalize.ps1  re-registers tasks/shortcut when task_spec_version bumps
  warp-update-check.ps1 one-shot check launched by the dashboard CHECK button
  installer.ps1         WPF installer / uninstaller + elevated -Worker
  warp.ico              app icon
build.ps1             stages runtime, zips it, signs update.json, assembles dist/
publish.ps1           creates the GitHub release with gh
gen-keys.ps1          generates keys/warp-private.xml + keys/warp-public.xml (offline)
test-update.ps1       offline test matrix (71 checks) against a loopback file server
admin/worker/         Cloudflare Worker + D1 schema + admin HTML (Wrangler project)
docs/                 README screenshots
```

## Build from source

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File gen-keys.ps1   # once; keep keys\ private
powershell -NoProfile -ExecutionPolicy Bypass -File build.ps1      # -> release\update.json + zip, dist\
powershell -NoProfile -ExecutionPolicy Bypass -File test-update.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File publish.ps1    # needs gh authenticated
```

`build.ps1` reads `VERSION`, `repo.txt` (`owner/repo`), `telemetry.txt` (ping URL, optional) and `package-base.txt` (optional `/dl` URL prefix for `package_url`; falls back to the GitHub release URL), replaces the public key and URLs in the staged `warp-update-lib.ps1`, runs an ASCII gate and parser check on every staged `.ps1`, then signs the manifest.

## Admin worker (private)

`admin/worker` is a Cloudflare Worker + D1 database. Routes:

- `POST /ping` - telemetry ingest (schema-checked, size-capped; stores only the two-letter Cloudflare country code, never the IP)
- `GET /dl/WarpAutoReset-<version>.zip` and `/dl/WarpAutoReset-Install.bat` - counted 302 redirects to the matching GitHub release asset (logged to the `downloads` table)
- `GET /admin?token=<ADMIN_TOKEN>` - admin shell (404 without the token)
- `GET /api/overview|downloads|updates|geo|installs` - JSON, `Authorization: Bearer <ADMIN_TOKEN>` (404 otherwise)
- Daily cron - snapshots GitHub release download counts into D1 and prunes old events and download hits

GitHub download counts come from the public Releases API (15-minute cache); the optional `GITHUB_TOKEN` secret lifts the rate limit. The admin token and repo coordinates are configured with Wrangler; nothing about the panel is linked from this repository's releases. Existing databases upgrade once with `admin/worker/migrate-geo.sql` (adds the `country` columns and the `downloads` table).

## Notes

- Rotation changes your exit IP only. If OpenCode's free limit is tied to your account rather than your IP, rotating will not reset it.
- Cloudflare reassigns from a small pool, so `SAME EDGE` happens; the watcher now re-rolls automatically up to `max_rotate_attempts` times before giving up and sending a toast. Auto-continue only fires on a real IP change.
- Auto-continue needs the OpenCode window title to match `window_title` in `settings.json`. If your terminal names the tab differently, change the regex.
- Rotation only counts as successful when Cloudflare's trace says `warp=on`. If WARP stays unregistered or disconnected, the raw ISP IP is never reported as a new IP: the watcher shows `WARP stayed disconnected`, retries registration with bounded timeouts, stops a wedged rotate task, and tries a user-level reconnect.
- The prompt button talks only to the OpenCode v2 background service on loopback; the Basic password is read from `service.json` on each click and never written to any log.
- Per-user state (watcher log, update state, install id, telemetry queue) lives in `%LOCALAPPDATA%\WarpAutoReset` - never executed.
