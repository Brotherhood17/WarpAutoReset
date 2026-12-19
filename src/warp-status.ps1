<#
    warp-status.ps1 - live proof for WARP auto-rotate.

    Reads the real state: scheduled tasks, the watcher process, WARP's own
    connection state, the live egress IP, and the rotation history written by
    the elevated warp-rotate.ps1. Nothing here is simulated.

    Usage:
        powershell -NoProfile -ExecutionPolicy Bypass -File warp-status.ps1
        powershell -NoProfile -ExecutionPolicy Bypass -File warp-status.ps1 -Watch
        powershell -NoProfile -ExecutionPolicy Bypass -File warp-status.ps1 -Brief
        powershell -NoProfile -ExecutionPolicy Bypass -File warp-status.ps1 -Json
#>
[CmdletBinding()]
param(
    [switch]$Watch,
    [switch]$Brief,
    [switch]$Json,
    [int]$RefreshSeconds = 5,
    [string]$BaseDir = ''
)

$ErrorActionPreference = 'SilentlyContinue'
$here = if ($BaseDir) { $BaseDir } elseif ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }

$RotateLog = Join-Path $here 'rotations.log'
$cli = Join-Path $env:ProgramFiles 'Cloudflare\Cloudflare WARP\warp-cli.exe'

# ---- collectors ------------------------------------------------------------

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

function Get-WarpState {
    if (-not (Test-Path $cli)) { return 'not installed' }
    $out = (& $cli status 2>&1 | Out-String)
    if ($out -match '(?im)^\s*(Status update:\s*)?Connected\b')    { return 'Connected' }
    if ($out -match '(?im)^\s*(Status update:\s*)?Disconnected\b') { return 'Disconnected' }
    if ($out -match '(?im)^\s*Status update:\s*Unable\b')          { return 'Unable' }
    return 'Unknown'
}

function Get-TaskState {
    param([string]$Name)
    $t = Get-ScheduledTask -TaskName $Name
    if ($t) { return $t.State } else { return 'missing' }
}

function Get-WatcherInfo {
    $procs = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
        Where-Object { $_.CommandLine -match '-File\s+"?[^"]*warp-autoreset\.ps1"?\s*$' })
    if (-not $procs.Count) { return $null }
    $p = $procs[0]
    $up = $null
    try { $up = (Get-Date) - (Get-Process -Id $p.ProcessId).StartTime } catch { }
    return [pscustomobject]@{ Pid = $p.ProcessId; Uptime = $up }
}

function Get-RotationHistory {
    if (-not (Test-Path $RotateLog)) { return @() }
    $rows = @()
    foreach ($line in (Get-Content -LiteralPath $RotateLog -ErrorAction SilentlyContinue)) {
        if ($line -match '^(?<ts>\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)\s+(?<from>\S+)\s+->\s+(?<to>\S+)\s*$') {
            $rows += [pscustomobject]@{
                Time = [datetime]::ParseExact($matches.ts, 'yyyy-MM-dd HH:mm:ss', $null)
                From = $matches.from
                To   = $matches.to
            }
        }
    }
    return $rows
}

function Get-InstallVersion {
    try {
        $vf = Join-Path $here 'VERSION'
        if (Test-Path -LiteralPath $vf) { return ([IO.File]::ReadAllText($vf)).Trim() }
    } catch { }
    return ''
}

function Get-Snapshot {
    $history = @(Get-RotationHistory)
    $today = @($history | Where-Object { $_.Time.Date -eq (Get-Date).Date })
    $week  = @($history | Where-Object { $_.Time -gt (Get-Date).AddDays(-7) })
    $last  = if ($history.Count) { $history[-1] } else { $null }
    $trace = Get-Trace

    [pscustomobject]@{
        TakenAt      = Get-Date
        Version      = Get-InstallVersion
        Watcher      = Get-WatcherInfo
        RotateTask   = Get-TaskState 'WarpRotate'
        WatcherTask  = Get-TaskState 'WarpAutoReset'
        Warp         = Get-WarpState
        Egress       = $trace.ip
        WarpRoute    = $trace.warp
        TotalRotates = $history.Count
        TodayRotates = $today.Count
        WeekRotates  = $week.Count
        LastRotate   = $last
        History      = $history
    }
}

# ---- renderers -------------------------------------------------------------

function Format-Uptime {
    param($Span)
    if (-not $Span) { return '?' }
    '{0:00}h {1:00}m' -f [int]$Span.TotalHours, $Span.Minutes
}

function Write-Rule {
    param([string]$Color = 'DarkCyan')
    Write-Host ('-' * 64) -ForegroundColor $Color
}

function Show-Snapshot {
    param($S)

    $alive = [bool]$S.Watcher
    $health = if ($alive -and $S.RotateTask -ne 'missing' -and $S.WatcherTask -ne 'missing') {
        @{ Text = 'LIVE'; Color = 'Green' }
    } elseif ($alive) {
        @{ Text = 'PARTIAL'; Color = 'Yellow' }
    } else {
        @{ Text = 'STOPPED'; Color = 'Red' }
    }

    Write-Host ''
    Write-Host ('WARP AUTO-ROTATE') -ForegroundColor White -NoNewline
    Write-Host ('   ' + $health.Text) -ForegroundColor $health.Color -NoNewline
    Write-Host ('   ' + $S.TakenAt.ToString('yyyy-MM-dd HH:mm:ss')) -ForegroundColor DarkGray -NoNewline
    if ($S.Version) { Write-Host ('   v' + $S.Version) -ForegroundColor DarkCyan -NoNewline }
    Write-Host ''
    Write-Rule

    Write-Host '  watcher     ' -NoNewline
    if ($alive) {
        Write-Host ('running  pid {0}  up {1}' -f $S.Watcher.Pid, (Format-Uptime $S.Watcher.Uptime)) -ForegroundColor Green
    } else {
        Write-Host 'not running  (start: Start-ScheduledTask WarpAutoReset)' -ForegroundColor Red
    }

    Write-Host '  tasks       ' -NoNewline
    $c1 = if ($S.RotateTask -eq 'missing') { 'Red' } else { 'Green' }
    Write-Host ("WarpRotate: {0}" -f $S.RotateTask) -ForegroundColor $c1 -NoNewline
    Write-Host '   ' -NoNewline
    $c2 = if ($S.WatcherTask -eq 'missing') { 'Red' } else { 'Green' }
    Write-Host ("WarpAutoReset: {0}" -f $S.WatcherTask) -ForegroundColor $c2

    Write-Host '  WARP        ' -NoNewline
    $wc = switch ($S.Warp) { 'Connected' { 'Green' } 'Disconnected' { 'Red' } default { 'Yellow' } }
    Write-Host $S.Warp -ForegroundColor $wc -NoNewline
    Write-Host '   egress  ' -ForegroundColor DarkGray -NoNewline
    Write-Host $S.Egress -ForegroundColor White -NoNewline
    $route = if ($S.WarpRoute -eq 'on') { ' via WARP' } elseif ($S.WarpRoute -eq 'off') { ' direct' } else { '' }
    Write-Host $route -ForegroundColor DarkGray

    Write-Host '  rotations   ' -NoNewline
    Write-Host ('{0} total' -f $S.TotalRotates) -ForegroundColor White -NoNewline
    Write-Host ("   {0} today" -f $S.TodayRotates) -ForegroundColor Cyan -NoNewline
    Write-Host ("   {0} this week" -f $S.WeekRotates) -ForegroundColor DarkCyan

    Write-Host '  last        ' -NoNewline
    if ($S.LastRotate) {
        Write-Host ($S.LastRotate.Time.ToString('yyyy-MM-dd HH:mm:ss')) -ForegroundColor White -NoNewline
        Write-Host '   ' -NoNewline
        Write-Host $S.LastRotate.From -ForegroundColor DarkGray -NoNewline
        Write-Host ' -> ' -ForegroundColor DarkGray -NoNewline
        $lc = if ($S.LastRotate.From -ne $S.LastRotate.To -and $S.LastRotate.To -ne 'not-connected') { 'Green' } else { 'Yellow' }
        Write-Host $S.LastRotate.To -ForegroundColor $lc
    } else {
        Write-Host 'no rotations recorded yet' -ForegroundColor Yellow
    }

    if (-not $Brief -and $S.TotalRotates -gt 0) {
        Write-Host ''
        Write-Host '  recent rotations' -ForegroundColor DarkCyan
        $tail = if ($S.TotalRotates -le 10) { $S.History } else { $S.History[-10..-1] }
        foreach ($r in $tail) {
            $changed = if ($r.To -eq 'not-connected') { 'failed' } elseif ($r.From -ne $r.To) { 'new ip' } else { 'same edge' }
            $cc = if ($r.To -eq 'not-connected') { 'Red' } elseif ($r.From -ne $r.To) { 'Green' } else { 'Yellow' }
            Write-Host ('   {0}   {1,-16} -> {2,-16} ' -f $r.Time.ToString('yyyy-MM-dd HH:mm:ss'), $r.From, $r.To) -NoNewline
            Write-Host $changed -ForegroundColor $cc
        }
    }

    if (-not $Brief) {
        Write-Host ''
        Write-Rule
        Write-Host '  watch live:  warp-status.ps1 -Watch' -ForegroundColor DarkGray
        Write-Host '  rotate now:  type /rotate in OpenCode' -ForegroundColor DarkGray
        Write-Host ''
    }
}

# ---- main ------------------------------------------------------------------

if ($Json) {
    $s = Get-Snapshot
    [pscustomobject]@{
        TakenAt      = $s.TakenAt.ToString('yyyy-MM-dd HH:mm:ss')
        Version      = $s.Version
        WatcherPid   = if ($s.Watcher) { $s.Watcher.Pid } else { $null }
        WatcherUp    = if ($s.Watcher -and $s.Watcher.Uptime) { Format-Uptime $s.Watcher.Uptime } else { $null }
        RotateTask   = [string]$s.RotateTask
        WatcherTask  = [string]$s.WatcherTask
        Warp         = $s.Warp
        Egress       = $s.Egress
        WarpRoute    = $s.WarpRoute
        TotalRotates = $s.TotalRotates
        TodayRotates = $s.TodayRotates
        WeekRotates  = $s.WeekRotates
        LastRotate   = if ($s.LastRotate) { $s.LastRotate.Time.ToString('yyyy-MM-dd HH:mm:ss') } else { $null }
        LastFrom     = if ($s.LastRotate) { $s.LastRotate.From } else { $null }
        LastTo       = if ($s.LastRotate) { $s.LastRotate.To } else { $null }
        History      = @($s.History | Select-Object -Last 10 | ForEach-Object {
            [pscustomobject]@{
                Time = $_.Time.ToString('yyyy-MM-dd HH:mm:ss')
                From = $_.From
                To   = $_.To
            }
        })
    } | ConvertTo-Json -Depth 4 -Compress
    return
}

if ($Watch) {
    try { $Host.UI.RawUI.WindowTitle = 'WARP Auto-Rotate - live status' } catch { }
    while ($true) {
        Clear-Host
        Show-Snapshot (Get-Snapshot)
        Start-Sleep -Seconds $RefreshSeconds
    }
}

Show-Snapshot (Get-Snapshot)
