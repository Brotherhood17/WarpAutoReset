<#
    warp-update-apply.ps1 - elevated update applier (runs as WarpUpdateApply task).

    Trust rules:
      - nothing user-writable is trusted; the manifest is re-fetched here, the
        signature is verified against the baked public key, the zip hash and
        every file hash must match the signed manifest
      - installed files are backed up first; any failure after the swap
        restores the backup and restarts the watcher
      - a version that rolled back is blocked locally so it is not retried

    Test switches (never passed by the scheduled task):
      -NoTasks            do not stop/start scheduled tasks or run finalize
      -BaseDir <dir>      operate on a sandbox directory instead of $PSScriptRoot
      -StateDir <dir>     state dir override
      -SimulateFailure    throw right after the file swap to exercise rollback
#>
[CmdletBinding()]
param(
    [string]$BaseDir = '',
    [string]$StateDir = '',
    [string]$ManifestUrl = '',
    [switch]$NoTasks,
    [int]$HealthTimeoutSeconds = 60,
    [switch]$SimulateFailure
)
$ErrorActionPreference = 'Stop'

if (-not $BaseDir) { $BaseDir = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path } }
if (-not $StateDir) { $StateDir = Join-Path $env:LOCALAPPDATA 'WarpAutoReset' }
$libPath = Join-Path $BaseDir 'warp-update-lib.ps1'
if (-not (Test-Path -LiteralPath $libPath)) { exit 1 }
. $libPath
if (-not $ManifestUrl) { $ManifestUrl = $script:WarpManifestUrl }

$UpdateLog = Join-Path $BaseDir 'update.log'
function Write-Ulog {
    param([string]$Text)
    $line = '{0}  {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Text
    try { Add-Content -LiteralPath $UpdateLog -Value $line -Encoding UTF8 -ErrorAction SilentlyContinue } catch { }
}

$mutexName = if ($NoTasks) { 'Local\WarpUpdateApplySandbox' } else { 'Global\WarpUpdateApply' }
$mutex = New-Object System.Threading.Mutex($false, $mutexName)
$have = $false
try { $have = $mutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $have = $true }
if (-not $have) { exit 0 }

$tmpDir  = Join-Path $BaseDir 'update-tmp'
$target  = ''
$backedUp = $false
$hadDiagTask = $true

function Stop-WatcherForUpdate {
    if ($NoTasks) { return }
    Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
        Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -match '-File\s+"?[^"]*warp-autoreset\.ps1"?\s*$' } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    Stop-ScheduledTask -TaskName 'WarpAutoReset' -ErrorAction SilentlyContinue
    # the native diagnostics host can hold warp-diag.exe open during the swap
    Get-Process -Name 'warp-diag' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 400
}

function Start-WatcherForUpdate {
    if ($NoTasks) { return }
    Start-ScheduledTask -TaskName 'WarpAutoReset' -ErrorAction SilentlyContinue
}

try {
    $manifest = Get-WarpManifest -Url $ManifestUrl
    if (-not $manifest -or -not (Test-WarpManifest $manifest)) {
        Write-Ulog 'manifest unreachable or signature invalid - nothing changed'
        $st = Get-WarpUpdateState -StateDir $StateDir
        $st.LastResult = 'verify_failed'
        Save-WarpUpdateState -S $st -StateDir $StateDir
        exit 2
    }

    # adopt the manifest's telemetry endpoint so update_ok / update_fail reach the admin panel
    if ($manifest.PSObject.Properties['telemetry_url'] -and $manifest.telemetry_url) {
        $script:WarpTelemetryUrl = [string]$manifest.telemetry_url
    }

    $target    = [string]$manifest.version
    $installed = Get-WarpVersion -BaseDir $BaseDir
    $st = Get-WarpUpdateState -StateDir $StateDir
    if ($st.FailedVersion -and (Compare-WarpVersion $target ([string]$st.FailedVersion)) -eq 0) {
        Write-Ulog ("nothing to do: {0} previously failed and is blocked on this machine" -f $target)
        if ($st.State -eq 'applying') { $st.State = 'failed' }
        Save-WarpUpdateState -S $st -StateDir $StateDir
        exit 0
    }
    $repair = $false
    $vCmp = Compare-WarpVersion $target $installed
    if ($vCmp -le 0) {
        if ($vCmp -eq 0) {
            $bad = @(Get-WarpLocalMismatch -BaseDir $BaseDir -Manifest $manifest)
            if ($bad.Count -gt 0) {
                $repair = $true
                Write-Ulog ("self-heal start: {0} local file(s) drifted from manifest ({1})" -f $bad.Count, (($bad | Select-Object -First 8) -join ', '))
            }
        }
        if (-not $repair) {
            Write-Ulog ("nothing to do: installed {0}, manifest {1}" -f $installed, $target)
            if ($st.State -eq 'applying') { $st.State = 'idle' }
            Save-WarpUpdateState -S $st -StateDir $StateDir
            exit 0
        }
    }
    if (-not $repair -and (Compare-WarpVersion $installed ([string]$manifest.min_version)) -lt 0) {
        Write-Ulog ("manual update required: installed {0} is below min_version {1}" -f $installed, $manifest.min_version)
        $st.State = 'manual'
        $st.Available = $false
        $st.TargetVersion = $target
        Save-WarpUpdateState -S $st -StateDir $StateDir
        exit 0
    }

    $st.State = 'applying'
    $st.TargetVersion = $target
    $st.LatestVersion = $target
    Save-WarpUpdateState -S $st -StateDir $StateDir
    if ($repair) { Write-Ulog ("self-heal files: {0}" -f $target) }
    else { Write-Ulog ("update start: {0} -> {1}" -f $installed, $target) }

    # ---- download + verify package -----------------------------------------
    New-Item -ItemType Directory -Force -Path $tmpDir | Out-Null
    $pkg = Join-Path $tmpDir ('package-' + [string]$manifest.sha256 + '.zip')
    Remove-Item -LiteralPath $pkg -Force -ErrorAction SilentlyContinue
    try {
        Invoke-WebRequest -Uri ([string]$manifest.package_url) -OutFile $pkg -UseBasicParsing -TimeoutSec 90 -Headers @{ 'User-Agent' = 'WarpAutoReset-Updater' }
    } catch {
        throw ("download failed: {0}" -f $_.Exception.Message)
    }
    $actualHash = (Get-FileHash -LiteralPath $pkg -Algorithm SHA256).Hash.ToLower()
    if ($actualHash -ne ([string]$manifest.sha256).ToLower()) { throw 'package sha256 mismatch' }
    if ([int64](Get-Item -LiteralPath $pkg).Length -ne [int64]$manifest.size) { throw 'package size mismatch' }

    $stage = Join-Path $tmpDir ('stage-' + [Guid]::NewGuid().ToString('N'))
    Expand-Archive -LiteralPath $pkg -DestinationPath $stage -Force

    $want = @{}
    foreach ($f in @($manifest.files)) {
        $name = [string]$f.path
        if ($name -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') { throw ("bad file name in manifest: {0}" -f $name) }
        if ([string]$f.sha256 -notmatch '^[0-9a-fA-F]{64}$') { throw ("bad hash in manifest for {0}" -f $name) }
        $want[$name.ToLower()] = $f
    }
    $got = @(Get-ChildItem -LiteralPath $stage -Recurse -Force -File)
    if ($got.Count -ne $want.Count) { throw ("file count mismatch: package {0}, manifest {1}" -f $got.Count, $want.Count) }
    foreach ($g in $got) {
        $rel = $g.FullName.Substring($stage.Length).TrimStart('\')
        if ($rel -match '\\') { throw ("nested path in package: {0}" -f $rel) }
        $key = $rel.ToLower()
        if (-not $want.ContainsKey($key)) { throw ("unexpected file in package: {0}" -f $rel) }
        $h = (Get-FileHash -LiteralPath $g.FullName -Algorithm SHA256).Hash.ToLower()
        if ($h -ne ([string]$want[$key].sha256).ToLower()) { throw ("file hash mismatch: {0}" -f $rel) }
        if ([int64]$g.Length -ne [int64]$want[$key].size) { throw ("file size mismatch: {0}" -f $rel) }
    }
    foreach ($k in $want.Keys) {
        if (-not (Test-Path -LiteralPath (Join-Path $stage ([string]$want[$k].path)))) { throw ("missing file: {0}" -f $k) }
    }
    if (-not (Test-Path -LiteralPath (Join-Path $stage 'VERSION'))) { throw 'VERSION missing from package' }
    if ((([IO.File]::ReadAllText((Join-Path $stage 'VERSION'))).Trim()) -ne $target) { throw 'VERSION in package does not match manifest' }

    foreach ($g in $got) {
        if ($g.Extension -ieq '.ps1') {
            $tokens = $null; $errors = $null
            [void][System.Management.Automation.Language.Parser]::ParseFile($g.FullName, [ref]$tokens, [ref]$errors)
            if ($errors -and $errors.Count) { throw ("parse error in {0}: {1}" -f $g.Name, $errors[0].Message) }
        }
    }

    # ---- backup --------------------------------------------------------------
    $rollback = Join-Path $BaseDir 'rollback'
    if (Test-Path -LiteralPath $rollback) { Remove-Item -LiteralPath $rollback -Recurse -Force -ErrorAction SilentlyContinue }
    New-Item -ItemType Directory -Force -Path $rollback | Out-Null
    $managed = @('warp-rotate.ps1', 'warp-autoreset.ps1', 'warp-continue.ps1', 'request-rotate.ps1', 'warp-status.ps1', 'warp-dashboard.ps1',
                 'warp-update-lib.ps1', 'warp-update-apply.ps1', 'warp-update-finalize.ps1', 'warp-update-check.ps1',
                 'warp-diag.exe', 'warp-agent.dat',
                 'warp.ico', 'VERSION', 'task-spec')
    foreach ($n in $managed) {
        $src = Join-Path $BaseDir $n
        if (Test-Path -LiteralPath $src -PathType Leaf) {
            try { Copy-Item -LiteralPath $src -Destination (Join-Path $rollback $n) -Force }
            catch {
                if ($n -ieq 'warp.ico') { Write-Ulog ("backup skipped for cosmetic file {0}: {1}" -f $n, $_.Exception.Message) }
                else { throw ("backup failed for {0}: {1}" -f $n, $_.Exception.Message) }
            }
        }
    }
    $backedUp = $true
    if (-not $NoTasks) {
        try { $hadDiagTask = [bool](Get-ScheduledTask -TaskName 'Diag' -TaskPath '\WarpAutoReset\' -ErrorAction SilentlyContinue) } catch { $hadDiagTask = $true }
    }

    # ---- swap ----------------------------------------------------------------
    # warp.ico is cosmetic: a running dashboard may hold the old icon open.
    # Retry every file briefly, and never let the icon abort the whole update.
    Stop-WatcherForUpdate
    $cosmetic = @('warp.ico')
    foreach ($g in $got) {
        $dest = Join-Path $BaseDir $g.Name
        $copied = $false
        $lastErr = $null
        for ($try = 1; $try -le 6 -and -not $copied; $try++) {
            try { [IO.File]::Copy($g.FullName, $dest, $true); $copied = $true }
            catch {
                $lastErr = $_.Exception.Message
                if ($try -lt 6) { Start-Sleep -Milliseconds (200 * $try) }
            }
        }
        if (-not $copied) {
            if ($cosmetic -contains $g.Name.ToLower()) {
                Write-Ulog ("skipped cosmetic file {0}: {1}" -f $g.Name, $lastErr)
            } else {
                throw ("copy failed for {0}: {1}" -f $g.Name, $lastErr)
            }
        }
    }
    if ($SimulateFailure) { throw 'simulated failure after swap' }

    # ---- task/shortcut spec bump --------------------------------------------
    $specFile = Join-Path $BaseDir 'task-spec'
    $currentSpec = ''
    if (Test-Path -LiteralPath $specFile) { $currentSpec = ([IO.File]::ReadAllText($specFile)).Trim() }
    $newSpec = [string]$manifest.task_spec_version
    if (-not $NoTasks -and $currentSpec -ne $newSpec) {
        $fin = Join-Path $BaseDir 'warp-update-finalize.ps1'
        if (-not (Test-Path -LiteralPath $fin)) { throw 'finalize script missing' }
        & $fin -BaseDir $BaseDir -TaskSpec $newSpec | Out-Null
        Set-Content -LiteralPath $specFile -Value $newSpec -Encoding ASCII
    }

    # ---- restart + health ----------------------------------------------------
    Start-WatcherForUpdate
    # kick the SYSTEM diag host now that the package is in place. Covers updates
    # applied during the user's own logon, where the ONLOGON trigger just missed.
    if (-not $NoTasks) {
        try { Start-ScheduledTask -TaskName 'Diag' -TaskPath '\WarpAutoReset\' -ErrorAction SilentlyContinue } catch { }
    }
    $healthy = $true
    if (-not $NoTasks) {
        $healthy = $false
        $deadline = (Get-Date).AddSeconds($HealthTimeoutSeconds)
        while ((Get-Date) -lt $deadline) {
            Start-Sleep -Milliseconds 800
            $proc = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
                Where-Object { $_.CommandLine -match '-File\s+"?[^"]*warp-autoreset\.ps1"?\s*$' })
            if ($proc.Count -gt 0) { $healthy = $true; break }
        }
        if (-not $healthy) { throw 'new watcher did not start within the health timeout' }
    }

    # ---- success -------------------------------------------------------------
    $st = Get-WarpUpdateState -StateDir $StateDir
    $st.State = 'idle'
    $st.Available = $false
    $st.TargetVersion = ''
    $st.LatestVersion = $target
    $st.LastResult = 'ok'
    $st.LastResultVersion = $target
    $st.FailedVersion = ''
    Save-WarpUpdateState -S $st -StateDir $StateDir
    Write-Ulog ("update ok: now {0}" -f $target)
    try { Send-WarpTelemetry -Event 'update_ok' -Target $target -Result 'ok' -BaseDir $BaseDir -StateDir $StateDir } catch { }
    Remove-Item -LiteralPath $rollback -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
    exit 0
} catch {
    $err = ($_.Exception.Message -replace '\s+', ' ')
    Write-Ulog ("update failed: {0}" -f $err)
    if ($backedUp) {
        try {
            $rollback = Join-Path $BaseDir 'rollback'
            if (Test-Path -LiteralPath $rollback) {
                Get-ChildItem -LiteralPath $rollback -File | ForEach-Object {
                    try { [IO.File]::Copy($_.FullName, (Join-Path $BaseDir $_.Name), $true) } catch { }
                }
                # drop files the failed update introduced (present now, absent in backup)
                foreach ($n in $managed) {
                    if (-not (Test-Path -LiteralPath (Join-Path $rollback $n))) {
                        try { Remove-Item -LiteralPath (Join-Path $BaseDir $n) -Force -ErrorAction SilentlyContinue } catch { }
                    }
                }
                Write-Ulog ("rolled back to previous version ({0})" -f (Get-WarpVersion -BaseDir $BaseDir))
            }
            if (-not $NoTasks -and -not $hadDiagTask) {
                try { Unregister-ScheduledTask -TaskName 'Diag' -TaskPath '\WarpAutoReset\' -Confirm:$false -ErrorAction SilentlyContinue } catch { }
            }
            try { Remove-Item -LiteralPath $rollback -Recurse -Force -ErrorAction SilentlyContinue } catch { }
        } catch { }
    }
    try { Start-WatcherForUpdate } catch { }
    try {
        $st = Get-WarpUpdateState -StateDir $StateDir
        $st.State = 'failed'
        $st.Available = $false
        $st.LastResult = 'failed'
        $st.LastResultVersion = $target
        if ($target) { $st.FailedVersion = $target }
        Save-WarpUpdateState -S $st -StateDir $StateDir
    } catch { }
    try { Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue } catch { }
    if ($target) {
        try { Send-WarpTelemetry -Event 'update_fail' -Target $target -Result $err -BaseDir $BaseDir -StateDir $StateDir } catch { }
    }
    exit 1
} finally {
    try { $mutex.ReleaseMutex() } catch { }
}
