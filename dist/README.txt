LABISTA  WARP Auto-Rotate (Fixed + GUI + auto-update)
=====================================================

A fresh Cloudflare WARP exit IP whenever OpenCode hits its free limit -
or on demand from a dark dashboard with one big button. Signed updates
install themselves in the background; the installer only needs running once.

Requirements:
  - Windows 10/11
  - Cloudflare WARP installed (the 1.1.1.1 app)
  - OpenCode installed

Install:
  1. Double-click WarpAutoReset-Install.bat
     (a black window flashes for a moment, then the LABISTA setup window opens)
  2. Click "Yes" on the Windows admin prompt
  3. Watch the six real steps finish, then hit "Open Dashboard"

Use the dashboard:
  - Start Menu -> LABISTA -> WARP Auto-Rotate
    or double-click WarpAutoReset-Dashboard.bat in this folder
  - Speedometer cluster: the needle rests on live WARP health (100% only
    when Cloudflare's trace says warp=on and WARP is connected, amber
    when the tunnel is up but not routing, red when WARP is off / direct
    IP) and revs to the redline while a rotation is running
  - Tell-tales for WARP client, egress route, watcher and rotate task;
    total / today / last rotation odometers; live egress IP inside the
    dial (auto-fits IPv4 and IPv6)
  - Rotation history: every before -> after IP pair, marked NEW IP,
    SAME EDGE or FAILED
  - ROTATE NOW (or F5) pulls a fresh exit IP in about 30 seconds
  - COPY IP copies the current egress IP
  - DIAGNOSE copies a bug-report bundle to the clipboard: version, task
    states, WARP state, egress IP and the last log lines
  - FEEDBACK opens the results and feedback thread on GitHub
    (github.com/Brotherhood17/WarpAutoReset/discussions/1)
  - Prompt button (self-serve): starts as PICK PROMPT - click it, pick any
    text file, and the path is saved and sent straight into the active
    OpenCode session through the local OpenCode v2 service API - no
    keyboard, no clipboard, no input box. After that it reads INJECT
    PROMPT; right-click to change or clear the file. Dropping a prompt at
    %LOCALAPPDATA%\WarpAutoReset\prompt.txt also works with no setup. The
    reply streams normally.
  - Footer shows the installed version, update state and a CHECK button

Automatic updates:
  - The watcher checks the signed release manifest at startup and roughly
    every 12 hours. When a newer signed version exists, WarpUpdateApply
    downloads it, verifies the RSA signature and every file hash, backs up
    the current runtime, swaps the files, restarts the watcher and health
    checks it. Any failure rolls back automatically.
  - No admin prompt for updates: the applier runs through a pre-registered
    scheduled task, the same pattern as WarpRotate.
  - Trust is an offline RSA signing key; a tampered, unsigned or downgraded
    manifest is rejected.
  - Dashboard CHECK runs the same check immediately.

Automatic rotation:
  - When OpenCode logs a free-usage limit, the background watcher starts
    the elevated WarpRotate task. WARP reconnects and your next message
    leaves from the new IP. OpenCode stays open.
  - Auto-continue: after a successful rotation the watcher brings the
    OpenCode terminal forward and types your prompt (default "continue")
    plus Enter, so the model picks up without a keystroke.
  - Same edge: if WARP hands back the same IP, the watcher re-rolls
    automatically up to max_rotate_attempts times (default 4, allowed 1-8).
    A fresh IP ends the loop, toasts, and triggers auto-continue. If every
    roll is same edge, or the egress IP cannot be read, a toast says so
    instead of failing silently.
  - Settings live in %LOCALAPPDATA%\WarpAutoReset\settings.json:
    auto_continue (true/false), continue_prompt (text), window_title
    (.NET regex matched against visible window titles), settle_ms,
    max_rotate_attempts (1-8, default 4).
    Optional prompt injection: inject_prompt_path (UTF-8 text file the
    prompt button sends; the file picker writes this key) and
    inject_session_id (pin one session instead of following the OpenCode
    window title). With neither key set, a file at
    %LOCALAPPDATA%\WarpAutoReset\prompt.txt is used automatically.
    Needs OpenCode v2 with its background service running; with no file
    the button reads PICK PROMPT and opens a file chooser.
  - Rotation only counts as a new IP when Cloudflare's trace says
    warp=on. If WARP stays off or unregistered, the watcher shows
    "WARP stayed disconnected" and tries to reconnect instead of calling
    your real ISP IP a rotation.
  - Manual: type /rotate inside OpenCode (or Ctrl+P, pick "rotate").
  - A Windows notification pops when the IP actually changes.

Anonymous stats:
  - The updater sends a small heartbeat to the LABISTA admin endpoint:
    random install id, app version, Windows version and update outcome.
    No file contents, no log lines, no IP address are stored. An
    unreachable endpoint is ignored and queued locally.
  - Delete %LOCALAPPDATA%\WarpAutoReset\install-id to reset the id.

Console status (for scripts / proof):
  - Double-click WarpAutoReset-Status.bat
  - WarpAutoReset-Status.bat -Watch    live refresh
  - WarpAutoReset-Status.bat -Json     machine-readable snapshot

Uninstall:
  - Run WarpAutoReset-Install.bat -Uninstall (approve the admin prompt)
    or from Command Prompt in this folder:
        WarpAutoReset-Install.bat -Uninstall
  - Removes all three tasks (WarpRotate, WarpAutoReset, WarpUpdateApply),
    the watcher, the runtime folder, per-user state, the /rotate command
    and the Start Menu shortcut. WARP is untouched.

Preview the setup window without installing:
        WarpAutoReset-Install.bat -Preview

Screenshots in this folder:
  preview-dashboard.png   the live dashboard with rotation history
  preview-installer.png   the setup window after a successful install

Layout / safety:
  - Runtime scripts + dashboard + rotation history live in
    %ProgramData%\WarpAutoReset. That folder is writable only by
    Administrators and SYSTEM; Users can read and run the scripts.
  - WarpRotate and WarpUpdateApply run only protected scripts from that
    folder, so user-writable files can never be run with admin rights.
  - Per-user state (watcher log, update state, rotate token) lives in
    %LOCALAPPDATA%\WarpAutoReset and is never executed.

Notes:
  - Rotation changes your exit IP only. If OpenCode's free limit is tied
    to your account rather than your IP, a rotate will not reset it.
  - Cloudflare reassigns from a small pool, so SAME EDGE happens; the
    watcher now re-rolls on its own up to max_rotate_attempts times before
    giving up. Auto-continue fires only on a real IP change.
  - A silent update never replaces warp.ico and retries every file copy,
    so an open dashboard cannot make an update fail.
  - Auto-continue matches the OpenCode window title; if your terminal
    names it differently, adjust window_title in settings.json. The
    watcher skips typing while you are actively using the keyboard
    and mouse (idle wait up to 20 seconds).
  - Rotations are capped at 6 per hour by the watcher; ROTATE NOW goes
    through the same watcher and the same cap.
