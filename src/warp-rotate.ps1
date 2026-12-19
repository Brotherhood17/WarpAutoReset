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
    $stamp  = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $before = (Get-Trace).ip
    Write-Detail "rotation start (before=$before)"

    $steps = @(
        @{ Name = 'disconnect';             Action = { & $cli disconnect } },
        @{ Name = 'registration delete';    Action = { & $cli registration delete } },
        @{ Name = 'restart CloudflareWARP'; Action = { Restart-Service -Name $svc -Force -ErrorAction Stop; Start-Sleep -Seconds 4 } },
        @{ Name = 'registration new';       Action = { & $cli --accept-tos registration new } },
        @{ Name = 'connect';                Action = { & $cli connect } }
    )

    foreach ($step in $steps) {
        Write-Host "  $($step.Name)..." -ForegroundColor Cyan
        try {
            $out  = & $step.Action 2>&1 | ForEach-Object { $_.ToString() }
            $text = (($out -join ' ') -replace '\s+', ' ').Trim()
            Write-Detail ("step {0}: ok{1}" -f $step.Name, $(if ($text) { " ($text)" } else { '' }))
        } catch {
            Write-Detail ("step {0}: error ({1})" -f $step.Name, (($_.Exception.Message -replace '\s+', ' ').Trim()))
        }
    }

    # warp-cli status prints "Status update: <state>". Anchor the match so
    # "Disconnected" (which contains "connected") can never read as Connected.
    $status = ''
    $deadline = (Get-Date).AddSeconds(35)
    do {
        Start-Sleep -Seconds 2
        $status = (& $cli status 2>&1 | Out-String)
    } while ($status -notmatch '(?im)^\s*(Status update:\s*)?Connected\b' -and (Get-Date) -lt $deadline)
    $connected = $status -match '(?im)^\s*(Status update:\s*)?Connected\b'
    Write-Detail ("status poll: connected={0}" -f $connected)

    # Confirm traffic actually egresses through WARP (trace says warp=on).
    $after  = 'unknown'
    $warpOn = $false
    for ($i = 0; $i -lt 15; $i++) {
        $t = Get-Trace
        if ($t.ip -ne 'unknown') {
            $after = $t.ip
            if ($t.warp -eq 'on') { $warpOn = $true; break }
        }
        Start-Sleep -Seconds 2
    }

    if ($connected) {
        $line = "{0}  {1} -> {2}" -f $stamp, $before, $after
        Write-Detail ("rotation done: connected, warp={0}, egress {1} -> {2}, unchanged={3}" -f $(if ($warpOn) { 'on' } else { 'off/unset' }), $before, $after, ($before -eq $after))
        Write-Host "  Connected.  $before -> $after" -ForegroundColor Green
    } else {
        $line = "{0}  {1} -> not-connected" -f $stamp, $before
        Write-Detail 'rotation failed: WARP did not report Connected within 35s'
        Write-Host '  WARP did not report Connected within 35s.' -ForegroundColor Yellow
    }

    try {
        Add-Content -LiteralPath $hist -Value $line -Encoding UTF8 -ErrorAction Stop
    } catch {
        Write-Detail ("could not write history: {0}" -f $_.Exception.Message)
    }

    if ($connected) { exit 0 } else { exit 1 }
} finally {
    try { if ($owned) { $mutex.ReleaseMutex() } } catch { }
    $mutex.Dispose()
    if ($Hold) { Invoke-Hold }
}
