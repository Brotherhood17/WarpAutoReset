<#
    warp-rotate.ps1 - Windows-native WARP IP rotation.

    Runs elevated from %ProgramData%\WarpAutoReset, a directory the signed-in
    user cannot write. Nothing here takes input from a user-writable path.

    Sequence on Windows:
        warp-cli disconnect -> warp-cli registration delete ->
        restart CloudflareWARP service -> warp-cli --accept-tos registration new ->
        warp-cli connect -> wait for Connected + warp=on -> record IP pair.

    Output:
        rotations.log       one "timestamp  before -> after" line per run
        rotate-detail.log   per-step output for troubleshooting
#>
[CmdletBinding()]
param(
    [switch]$DryRun,
    [switch]$Hold
)

$ErrorActionPreference = 'Continue'
$here   = $PSScriptRoot
$hist   = Join-Path $here 'rotations.log'
$detail = Join-Path $here 'rotate-detail.log'
$cli    = Join-Path $env:ProgramFiles 'Cloudflare\Cloudflare WARP\warp-cli.exe'
$svc    = 'CloudflareWARP'

function Write-Detail {
    param([string]$Text)
    try {
        $stamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
        Add-Content -LiteralPath $detail -Value ("{0}  {1}" -f $stamp, $Text) -Encoding UTF8 -ErrorAction Stop
    } catch { }
}

function Invoke-Hold {
    try { [console]::beep(880, 90); [console]::beep(1180, 130) } catch { }
    $keep = $false
    for ($i = 6; $i -ge 1; $i--) {
        Write-Host ("  closing in {0}s  -  press any key to keep open" -f $i) -ForegroundColor DarkGray
        try {
            if (-not [Console]::IsInputRedirected -and [Console]::KeyAvailable) {
                [void][Console]::ReadKey($true)
                $keep = $true
                break
            }
        } catch { }
        Start-Sleep -Milliseconds 1000
    }
    if ($keep) { Write-Host ""; Read-Host "  press Enter to close" | Out-Null }
}

function Get-Trace {
    foreach ($u in @('https://1.1.1.1/cdn-cgi/trace', 'https://cloudflare.com/cdn-cgi/trace')) {
        try {
            $content = (Invoke-WebRequest -Uri $u -UseBasicParsing -TimeoutSec 8).Content
            $h = @{}
            foreach ($line in ($content -split "`n")) {
                $eq = $line.IndexOf('=')
                if ($eq -gt 0) { $h[$line.Substring(0, $eq).Trim()] = $line.Substring($eq + 1).Trim() }
            }
            if ($h.ContainsKey('ip') -and $h['ip']) {
                $warp = if ($h.ContainsKey('warp')) { $h['warp'] } else { '' }
                return @{ ip = $h['ip']; warp = $warp }
            }
        } catch { }
    }
    return @{ ip = 'unknown'; warp = '' }
}

function Invoke-Cli {
    # warp-cli can block forever when the daemon is wedged (or missing a
    # registration). Every call is bounded so a bad state can never hang the
    # rotation task or the scheduled-task state machine.
    param([string[]]$CliArgs, [int]$TimeoutSeconds = 25)
    $id  = "warp-cli-$PID-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
    $out = Join-Path $env:TEMP "$id.out"
    $err = Join-Path $env:TEMP "$id.err"
    try {
        $p = Start-Process -FilePath $cli -ArgumentList $CliArgs -NoNewWindow -PassThru -RedirectStandardOutput $out -RedirectStandardError $err
        if (-not $p.WaitForExit($TimeoutSeconds * 1000)) {
            try { $p.Kill() } catch { }
            try { [void]$p.WaitForExit(3000) } catch { }
            return @{ ok = $false; timedOut = $true; text = "timeout after ${TimeoutSeconds}s" }
        }
        $parts = @()
        if (Test-Path -LiteralPath $out) { $parts += [IO.File]::ReadAllText($out) }
        if (Test-Path -LiteralPath $err) { $parts += [IO.File]::ReadAllText($err) }
        $text = ((($parts -join ' ') -replace '\s+', ' ').Trim())
        # PS 5.1 Start-Process -PassThru can report a null ExitCode for very
        # short-lived console tools; warp-cli prints "Success" on success.
        $ok = ($p.ExitCode -eq 0) -or ($text -match '\bSuccess\b')
        return @{ ok = $ok; timedOut = $false; text = $text }
    } catch {
        return @{ ok = $false; timedOut = $false; text = ($_.Exception.Message -replace '\s+', ' ') }
    } finally {
        Remove-Item -LiteralPath $out, $err -Force -ErrorAction SilentlyContinue
    }
}

function Format-Step {
    param([string]$Name, $Result)
    if ($Result.ok) { return ("step {0}: ok{1}" -f $Name, $(if ($Result.text) { " ($($Result.text))" } else { '' })) }
    return ("step {0}: FAILED{1}" -f $Name, $(if ($Result.text) { " ($($Result.text))" } else { '' }))
}

function Wait-Daemon {
    param([int]$Seconds = 25)
    $deadline = (Get-Date).AddSeconds($Seconds)
    while ((Get-Date) -lt $deadline) {
        $r = Invoke-Cli -CliArgs @('status') -TimeoutSeconds 6
        if (-not $r.timedOut -and $r.text -and $r.text -notmatch 'Unable to connect') { return $true }
        Start-Sleep -Milliseconds 900
    }
    return $false
}

function Test-WarpConnected {
    param($Result)
    return ([string]$Result.text -match '(?im)^\s*(Status update:\s*)?Connected\b')
}

if (-not (Test-Path $cli)) {
    Write-Detail "fatal: warp-cli not found: $cli"
    Write-Host "  warp-cli not found: $cli" -ForegroundColor Red
    if ($Hold) { Invoke-Hold }
    exit 2
}

$elevated = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $elevated -and -not $DryRun) {
    Write-Detail 'fatal: not elevated'
    Write-Host '  run elevated: registration and service restart need admin.' -ForegroundColor Red
    if ($Hold) { Invoke-Hold }
    exit 3
}

if ($DryRun) {
    Write-Host "WARP rotate dry-run  $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')" -ForegroundColor White
    Write-Host '  would run: disconnect -> registration delete -> restart CloudflareWARP -> registration new -> connect' -ForegroundColor DarkGray
    Write-Detail 'dry-run'
    if ($Hold) { Invoke-Hold }
    exit 0
}

# one rotation at a time, machine-wide
$mutex = New-Object System.Threading.Mutex($false, 'Global\WarpRotate')
$owned = $false
try { $owned = $mutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $owned = $true }
if (-not $owned) {
    Write-Detail 'another rotation is already running; exiting'
    exit 0
}

try {
    $stamp   = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $tb      = Get-Trace
    $startIp = $tb.ip
    Write-Detail ("rotation start (before={0}, warp={1})" -f $startIp, $(if ($tb.warp) { $tb.warp } else { 'unknown' }))

    # --- teardown ---------------------------------------------------------
    Write-Host '  disconnect...' -ForegroundColor Cyan
    $r = Invoke-Cli -CliArgs @('disconnect') -TimeoutSeconds 15
    Write-Detail (Format-Step 'disconnect' $r)

    Write-Host '  registration delete...' -ForegroundColor Cyan
    $r = Invoke-Cli -CliArgs @('registration', 'delete') -TimeoutSeconds 15
    Write-Detail (Format-Step 'registration delete' $r)

    Write-Host '  restart CloudflareWARP...' -ForegroundColor Cyan
    try {
        Restart-Service -Name $svc -Force -ErrorAction Stop
        Start-Sleep -Seconds 2
        $daemon = Wait-Daemon -Seconds 25
        Write-Detail ("step restart {0}: ok (daemon ready={1})" -f $svc, $daemon)
    } catch {
        Write-Detail ("step restart {0}: FAILED ({1})" -f $svc, (($_.Exception.Message -replace '\s+', ' ').Trim()))
    }

    # --- registration new: bounded, retried with a daemon bounce ----------
    $regOk = $false
    for ($i = 1; $i -le 3; $i++) {
        Write-Host ("  registration new ({0}/3)..." -f $i) -ForegroundColor Cyan
        $r = Invoke-Cli -CliArgs @('--accept-tos', 'registration', 'new') -TimeoutSeconds 35
        Write-Detail ("step registration new try {0}: {1}{2}" -f $i, $(if ($r.ok) { 'ok' } else { 'FAILED' }), $(if ($r.text) { " ($($r.text))" } else { '' }))
        if ($r.ok -or $r.text -match 'Success') { $regOk = $true; break }
        if ($i -lt 3) {
            try { Restart-Service -Name $svc -Force -ErrorAction Stop } catch { }
            [void](Wait-Daemon -Seconds 20)
            Start-Sleep -Seconds 2
        }
    }

    # --- connect: status must read Connected, twice at most ---------------
    $connected = $false
    for ($i = 1; $i -le 2 -and -not $connected; $i++) {
        Write-Host '  connect...' -ForegroundColor Cyan
        $r = Invoke-Cli -CliArgs @('connect') -TimeoutSeconds 15
        Write-Detail (Format-Step "connect try $i" $r)
        $deadline = (Get-Date).AddSeconds(30)
        do {
            Start-Sleep -Seconds 2
            $st = Invoke-Cli -CliArgs @('status') -TimeoutSeconds 8
            $connected = Test-WarpConnected $st
        } while (-not $connected -and (Get-Date) -lt $deadline)
    }
    Write-Detail ("status poll: connected={0} (registration ok={1})" -f $connected, $regOk)

    # --- confirm traffic actually egresses through WARP (trace warp=on) ----
    $after  = 'unknown'
    $warpOn = $false
    for ($i = 0; $i -lt 15; $i++) {
        $t = Get-Trace
        if ($t.ip -ne 'unknown') { $after = $t.ip }
        if ($t.warp -eq 'on') { $warpOn = $true; break }
        Start-Sleep -Seconds 2
    }

    # The trace is the ground truth: Connected without warp=on means traffic
    # is still leaving on the real ISP IP.
    $ok = $warpOn
    if ($ok) {
        $line = "{0}  {1} -> {2}" -f $stamp, $startIp, $after
        Write-Detail ("rotation done: connected={0}, warp=on, egress {1} -> {2}, unchanged={3}" -f $connected, $startIp, $after, ($startIp -eq $after))
        Write-Host "  Connected.  $startIp -> $after" -ForegroundColor Green
    } else {
        $line = "{0}  {1} -> not-connected" -f $stamp, $startIp
        Write-Detail ("rotation FAILED: connected={0}, warp={1}, egress {2}" -f $connected, $(if ($warpOn) { 'on' } else { 'off/unset' }), $after)
        Write-Host ("  WARP did not come back (connected={0}, warp={1})." -f $connected, $(if ($warpOn) { 'on' } else { 'off' })) -ForegroundColor Yellow
    }

    try {
        Add-Content -LiteralPath $hist -Value $line -Encoding UTF8 -ErrorAction Stop
    } catch {
        Write-Detail ("could not write history: {0}" -f $_.Exception.Message)
    }

    if ($ok) { exit 0 } else { exit 1 }
} finally {
    try { if ($owned) { $mutex.ReleaseMutex() } } catch { }
    $mutex.Dispose()
    if ($Hold) { Invoke-Hold }
}
