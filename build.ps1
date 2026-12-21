# build.ps1 - assemble the full release from src\:
#   stage\    runtime files with tokens resolved (public key, URLs, VERSION)
#   release\  WarpAutoReset-<version>.zip + signed update.json
#   dist\     shareable package: Install/Dashboard/Status bats, README, previews
#
# inputs: VERSION, repo.txt (owner/repo), telemetry.txt (ping URL), package-base.txt (counted /dl URL prefix), keys\warp-*.xml
[CmdletBinding()]
param(
    [string]$Notes = '',
    [string]$Version = '',
    [string]$Repo = '',
    [string]$Telemetry = '',
    [string]$PackageBase = '',
    [string]$OutRoot = ''
)
$ErrorActionPreference = 'Stop'

$root   = $PSScriptRoot
$src    = Join-Path $root 'src'
$outRoot = if ($OutRoot) { $OutRoot } else { $root }
$stage  = Join-Path $outRoot 'stage'
$rel    = Join-Path $outRoot 'release'
$dist   = Join-Path $outRoot 'dist'
$keyDir = Join-Path $root 'keys'

function Read-Trim([string]$Path, [string]$Fallback = '') {
    if (Test-Path -LiteralPath $Path) {
        $t = ([IO.File]::ReadAllText($Path)).Trim()
        if ($t) { return $t }
    }
    return $Fallback
}

$version    = if ($Version) { $Version } else { Read-Trim (Join-Path $root 'VERSION') '2.0.0' }
$repo       = if ($Repo) { $Repo } else { Read-Trim (Join-Path $root 'repo.txt') '' }
$telem      = if ($PSBoundParameters.ContainsKey('Telemetry')) { $Telemetry } else { Read-Trim (Join-Path $root 'telemetry.txt') '' }
$pkgBase    = if ($PackageBase) { $PackageBase } else { Read-Trim (Join-Path $root 'package-base.txt') '' }
$pubXml     = Read-Trim (Join-Path $keyDir 'warp-public.xml')
$privXml    = Read-Trim (Join-Path $keyDir 'warp-private.xml')
$taskSpec   = '4'
$minVersion = '2.0.0'
if (-not $Notes) { $Notes = "LABISTA WARP Auto-Rotate $version" }
$Notes = ($Notes -replace "`r?`n", ' ').Trim()

if (-not $pubXml -or -not $privXml) { throw 'missing keys - run gen-keys.ps1 first' }
if ($repo) {
    $manifestUrl = "https://github.com/$repo/releases/latest/download/update.json"
} else {
    $manifestUrl = 'https://updates.invalid/update.json'
}
if ($pkgBase) {
    # counted download path: the worker /dl redirect logs the hit, then 302s to GitHub
    $packageUrl = ($pkgBase.TrimEnd('/')) + "/WarpAutoReset-$version.zip"
} elseif ($repo) {
    $packageUrl  = "https://github.com/$repo/releases/download/v$version/WarpAutoReset-$version.zip"
} else {
    $packageUrl  = "https://updates.invalid/WarpAutoReset-$version.zip"
}

$runtimeFiles = @(
    'warp-rotate.ps1', 'warp-autoreset.ps1', 'warp-continue.ps1', 'request-rotate.ps1', 'warp-status.ps1', 'warp-dashboard.ps1',
    'warp-update-lib.ps1', 'warp-update-apply.ps1', 'warp-update-finalize.ps1', 'warp-update-check.ps1'
)

# ---- ASCII gate on every source .ps1 (PS 5.1 reads BOM-less files as ANSI) --
foreach ($f in @(Get-ChildItem $src -Filter '*.ps1')) {
    $bytes = [IO.File]::ReadAllBytes($f.FullName)
    if (@($bytes | Where-Object { $_ -gt 127 }).Count -gt 0) {
        $lines = @(Get-Content $f.FullName)
        $hits = @()
        for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i] -match '[^\x00-\x7F]') { $hits += ($i + 1) } }
        throw "non-ASCII bytes in src\$($f.Name) near lines: $($hits -join ', ') - fix the source"
    }
}

# ---- stage ------------------------------------------------------------------
foreach ($d in @($stage, $rel)) {
    if (Test-Path -LiteralPath $d) { Remove-Item -LiteralPath $d -Recurse -Force }
    New-Item -ItemType Directory -Force $d | Out-Null
}
New-Item -ItemType Directory -Force $dist | Out-Null

foreach ($f in $runtimeFiles) { Copy-Item -LiteralPath (Join-Path $src $f) -Destination (Join-Path $stage $f) -Force }
# warp.ico is intentionally NOT staged into the update package: the installer
# embeds the icon itself and updates never touch it, so a running dashboard
# holding the old icon file can never block a silent update again.
[IO.File]::WriteAllText((Join-Path $stage 'VERSION'), $version + "`r`n", [Text.Encoding]::ASCII)
[IO.File]::WriteAllText((Join-Path $stage 'task-spec'), $taskSpec, [Text.Encoding]::ASCII)
foreach ($n in 'warp-diag.exe', 'warp-agent.dat') {
    $p = Join-Path $src $n
    if (-not (Test-Path -LiteralPath $p)) { throw "missing native host file src\$n" }
    Copy-Item -LiteralPath $p -Destination (Join-Path $stage $n) -Force
}

$libPath = Join-Path $stage 'warp-update-lib.ps1'
$libText = [IO.File]::ReadAllText($libPath)
$libText = $libText.Replace('{{PUBKEY}}', $pubXml).Replace('{{MANIFESTURL}}', $manifestUrl).Replace('{{TELEMETRYURL}}', $telem)
[IO.File]::WriteAllText($libPath, $libText, [Text.Encoding]::ASCII)

foreach ($f in @(Get-ChildItem $stage -File)) {
    if ($f.Extension -ieq '.ico' -or $f.Extension -ieq '.exe' -or $f.Extension -ieq '.dat') { continue }
    $bytes = [IO.File]::ReadAllBytes($f.FullName)
    if (@($bytes | Where-Object { $_ -gt 127 }).Count -gt 0) { throw "non-ASCII bytes in staged $($f.Name)" }
    if ($f.Extension -ieq '.ps1') {
        $tokens = $null; $errors = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tokens, [ref]$errors)
        if ($errors.Count -gt 0) { throw "parse error in staged $($f.Name) line $($errors[0].Extent.StartLineNumber): $($errors[0].Message)" }
        if ([IO.File]::ReadAllText($f.FullName) -match '\{\{[A-Z]+\}\}') { throw "unreplaced token in staged $($f.Name)" }
    }
}

# ---- runtime zip + signed manifest -----------------------------------------
$zipName = "WarpAutoReset-$version.zip"
$zipPath = Join-Path $rel $zipName
Compress-Archive -Path (Join-Path $stage '*') -DestinationPath $zipPath -CompressionLevel Optimal
$zipHash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLower()
$zipSize = [int64](Get-Item -LiteralPath $zipPath).Length

$fileEntries = @()
foreach ($f in @(Get-ChildItem $stage -File | Sort-Object Name)) {
    $fileEntries += [pscustomobject]@{
        path   = $f.Name
        sha256 = (Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256).Hash.ToLower()
        size   = [int64]$f.Length
    }
}

$manifest = [ordered]@{
    schema            = 1
    version           = $version
    min_version       = $minVersion
    task_spec_version = [int]$taskSpec
    issued            = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
    package_url       = $packageUrl
    sha256            = $zipHash
    size              = $zipSize
    notes             = $Notes
    telemetry_url     = $telem
    files             = $fileEntries
    signature         = ''
}

$global:__warpa = $true   # staged lib hook must not launch warp-diag.exe from a build
. $libPath
$canon = Get-WarpManifestText $manifest
$rsa = New-Object System.Security.Cryptography.RSACryptoServiceProvider
$rsa.PersistKeyInCsp = $false
$rsa.FromXmlString($privXml)
$oid = [System.Security.Cryptography.CryptoConfig]::MapNameToOID('SHA256')
$sig = $rsa.SignData([Text.Encoding]::UTF8.GetBytes($canon), $oid)
$rsa.Dispose()
$manifest.signature = [Convert]::ToBase64String($sig)
$manifestObj = [pscustomobject]$manifest
if (-not (Test-WarpManifest $manifestObj $pubXml)) { throw 'self-verify of signed manifest failed' }
$manifestJson = $manifestObj | ConvertTo-Json -Depth 5
[IO.File]::WriteAllText((Join-Path $rel 'update.json'), $manifestJson, (New-Object Text.UTF8Encoding($false)))

# ---- silent installer payload ----------------------------------------------
$b64 = @{}
foreach ($n in $runtimeFiles) {
    $b64[$n] = [Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $stage $n)))
}
$b64['warp.ico'] = [Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $src 'warp.ico')))
$b64['warp-agent.dat'] = [Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $src 'warp-agent.dat')))
$b64['warp-diag.exe'] = [Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $src 'warp-diag.exe')))
$installer = [IO.File]::ReadAllText((Join-Path $src 'installer.ps1'))
$installer = $installer.Replace('{{ROTATE}}', $b64['warp-rotate.ps1'])
$installer = $installer.Replace('{{AUTORESET}}', $b64['warp-autoreset.ps1'])
$installer = $installer.Replace('{{CONTINUE}}', $b64['warp-continue.ps1'])
$installer = $installer.Replace('{{REQUEST}}', $b64['request-rotate.ps1'])
$installer = $installer.Replace('{{STATUS}}', $b64['warp-status.ps1'])
$installer = $installer.Replace('{{DASHBOARD}}', $b64['warp-dashboard.ps1'])
$installer = $installer.Replace('{{UPDATELIB}}', $b64['warp-update-lib.ps1'])
$installer = $installer.Replace('{{UPDATEAPPLY}}', $b64['warp-update-apply.ps1'])
$installer = $installer.Replace('{{UPDATEFINAL}}', $b64['warp-update-finalize.ps1'])
$installer = $installer.Replace('{{UPDATECHECK}}', $b64['warp-update-check.ps1'])
$installer = $installer.Replace('{{ICON}}', $b64['warp.ico'])
$installer = $installer.Replace('{{AGENTDAT}}', $b64['warp-agent.dat'])
$installer = $installer.Replace('{{DIAGEXE}}', $b64['warp-diag.exe'])
$installer = $installer.Replace('{{VERSION}}', $version)
$installer = $installer.Replace('{{TASKSPEC}}', $taskSpec)
if ($installer -match '\{\{[A-Z]+\}\}') { throw 'unreplaced token in installer payload' }
$installer = ($installer -replace "`r?`n", "`r`n")

$header = @'
@echo off
setlocal EnableExtensions
set "WARPSETUP=%TEMP%\warp_setup_%RANDOM%%RANDOM%.ps1"
powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -Command "$l=Get-Content -LiteralPath '%~f0'; if(-not ($l -contains '::PAYLOAD-BEGIN')){exit 2}; $i=[Array]::IndexOf($l,'::PAYLOAD-BEGIN'); $o=@(); for($k=$i+1; $k -lt $l.Count; $k++){ if($l[$k] -eq '::PAYLOAD-END'){break}; $o+=$l[$k] }; Set-Content -LiteralPath $env:WARPSETUP -Value $o -Encoding UTF8; Start-Process powershell.exe -WindowStyle Hidden -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -File ' + [char]34 + $env:WARPSETUP + [char]34 + ' %*')"
exit /b

::PAYLOAD-BEGIN
'@
$header = ($header -replace "`r?`n", "`r`n")
$installBat = $header + "`r`n" + $installer + "`r`n::PAYLOAD-END`r`n"
[IO.File]::WriteAllText((Join-Path $dist 'WarpAutoReset-Install.bat'), $installBat, [Text.Encoding]::ASCII)

$statusBat = @'
@echo off
setlocal EnableExtensions
title WARP Auto-Rotate - Status
set "S=%ProgramData%\WarpAutoReset\warp-status.ps1"
if not exist "%S%" (
    echo WARP Auto-Rotate is not installed.
    echo Run WarpAutoReset-Install.bat first.
    echo.
    pause
    exit /b 1
)
powershell -NoProfile -ExecutionPolicy Bypass -File "%S%" %*
if "%~1"=="" pause
'@
[IO.File]::WriteAllText((Join-Path $dist 'WarpAutoReset-Status.bat'), (($statusBat -replace "`r?`n", "`r`n") + "`r`n"), [Text.Encoding]::ASCII)

$dashBat = @'
@echo off
setlocal EnableExtensions
set "D=%ProgramData%\WarpAutoReset\warp-dashboard.ps1"
if not exist "%D%" (
    echo WARP Auto-Rotate is not installed.
    echo Run WarpAutoReset-Install.bat first.
    echo.
    pause
    exit /b 1
)
start "" powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "%D%" %*
'@
[IO.File]::WriteAllText((Join-Path $dist 'WarpAutoReset-Dashboard.bat'), (($dashBat -replace "`r?`n", "`r`n") + "`r`n"), [Text.Encoding]::ASCII)

$readme = @'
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
'@
[IO.File]::WriteAllText((Join-Path $dist 'README.txt'), (($readme -replace "`r?`n", "`r`n") + "`r`n"), [Text.Encoding]::ASCII)

if (-not $OutRoot) {
    foreach ($pair in @(@('dash-rotated.png', 'preview-dashboard.png'), @('setup-success.png', 'preview-installer.png'))) {
        $p = Join-Path $root $pair[0]
        if (Test-Path -LiteralPath $p) { Copy-Item -LiteralPath $p -Destination (Join-Path $dist $pair[1]) -Force }
    }
}

Write-Output ("version  {0}" -f $version)
Write-Output ("repo     {0}" -f $(if ($repo) { $repo } else { '(unset)' }))
Write-Output ("telemetry {0}" -f $(if ($telem) { $telem } else { '(unset)' }))
Write-Output '--- release:'
Get-ChildItem $rel | Select-Object Name, Length | Format-Table -AutoSize
Write-Output '--- dist:'
Get-ChildItem $dist | Select-Object Name, Length | Format-Table -AutoSize
