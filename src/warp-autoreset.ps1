<#
    warp-autoreset.ps1 - watch OpenCode's log for the free-usage limit and
    rotate WARP to a fresh exit IP. No restart: OpenCode and the session stay
    open, and your next message leaves from the new IP.

    Runs as the signed-in user with a limited token. It reads the OpenCode
    log, starts the elevated WarpRotate task, and writes its own state under
    %LOCALAPPDATA%\WarpAutoReset. No elevated process reads anything this
    script writes.

    Trigger : a NEW "Free usage limit reached" line in the OpenCode log, or a
              manual trigger file written by the /rotate button.
    Action  : start the elevated WarpRotate task, wait for it, compare egress,
              then type the continue prompt into the OpenCode window.
#>
[CmdletBinding()]
param(
    [int]$CooldownMinutes = 2,
    [int]$MaxPerHour = 6,
    [int]$ManualDelaySeconds = 2,
    [string]$LogPath = (Join-Path $env:USERPROFILE '.local\share\opencode\log\opencode.log'),
    [string]$StateDir = (Join-Path $env:LOCALAPPDATA 'WarpAutoReset'),
    [string]$MutexName = 'Local\WarpAutoReset',
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'

$here           = $PSScriptRoot
$RotateTask     = 'WarpRotate'
$RotateScript   = Join-Path $here 'warp-rotate.ps1'
$UpdateLib      = Join-Path $here 'warp-update-lib.ps1'
$ContinueLib    = Join-Path $here 'warp-continue.ps1'
$SettingsFile   = Join-Path $StateDir 'settings.json'
$StateLog       = Join-Path $StateDir 'watcher.log'
$TriggerFile    = Join-Path $StateDir 'rotate-now.trigger'
$TriggerPattern = 'Free usage limit reached|used today''s free messages|QuotaExceeded'

New-Item -ItemType Directory -Force -Path $StateDir | Out-Null

function Write-Log {
    param([string]$Text, [string]$Color = 'Gray')
    $line = '{0}  {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Text
    Write-Host $line -ForegroundColor $Color
    try { Add-Content -Path $StateLog -Value $line -Encoding UTF8 } catch { }
}

# single instance
$mutex = New-Object System.Threading.Mutex($false, $MutexName)
$haveMutex = $false
try { $haveMutex = $mutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $haveMutex = $true }
if (-not $haveMutex) {
    Write-Host 'warp-autoreset is already running.' -ForegroundColor Yellow
    exit 0
}

# wait briefly for the OpenCode log (task may start at logon before OpenCode)
for ($i = 0; $i -lt 30 -and -not (Test-Path $LogPath); $i++) { Start-Sleep -Seconds 2 }
if (-not (Test-Path $LogPath)) {
    Write-Log "OpenCode log not found: $LogPath" 'Red'
    exit 1
}

# keep our own state log small
try {
    $item = Get-Item -LiteralPath $StateLog -ErrorAction SilentlyContinue
    if ($item -and $item.Length -gt 2MB) {
        $tail = @(Get-Content -LiteralPath $StateLog -Tail 400 -ErrorAction SilentlyContinue)
        Set-Content -LiteralPath $StateLog -Value $tail -Encoding UTF8 -ErrorAction SilentlyContinue
    }
} catch { }

# signed auto-update helpers (optional; the watcher keeps working without them)
try { if (Test-Path -LiteralPath $UpdateLib) { . $UpdateLib } } catch { }

# auto-continue helpers (optional; rotation still works without them)
try {
    if (Test-Path -LiteralPath $ContinueLib) {
        . $ContinueLib
        if (Get-Command 'Initialize-WarpContinueSettings' -ErrorAction SilentlyContinue) {
            [void](Initialize-WarpContinueSettings -Path $SettingsFile)
        }
    }
} catch { }

# read only the bytes appended since the last offset --------------------------
function Get-NewLogChunk {
    param([ref]$Offset)
    $len = (Get-Item $LogPath).Length
    if ($len -lt $Offset.Value) { $Offset.Value = 0 }   # truncated / rotated
    if ($len -eq $Offset.Value) { return $null }
    $fs = [System.IO.File]::Open($LogPath, 'Open', 'Read', 'ReadWrite')
    try {
        $fs.Seek($Offset.Value, 'Begin') | Out-Null
        $sr = New-Object System.IO.StreamReader($fs, [System.Text.Encoding]::UTF8)
        $chunk = $sr.ReadToEnd()
        $Offset.Value = $fs.Position
        return $chunk
    } finally { $fs.Dispose() }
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

function Get-EgressIp { (Get-Trace).ip }

function Invoke-WarpCli {
    # bounded warp-cli call for watcher-side repair (never blocks the loop)
    param([string[]]$CliArgs, [int]$TimeoutSeconds = 12)
    $cli = Join-Path $env:ProgramFiles 'Cloudflare\Cloudflare WARP\warp-cli.exe'
    if (-not (Test-Path -LiteralPath $cli)) { return @{ ok = $false; text = 'warp-cli not found' } }
    $id  = "warp-w-$PID-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
    $out = Join-Path $env:TEMP "$id.out"
    $err = Join-Path $env:TEMP "$id.err"
    try {
        $p = Start-Process -FilePath $cli -ArgumentList $CliArgs -NoNewWindow -PassThru -RedirectStandardOutput $out -RedirectStandardError $err
        if (-not $p.WaitForExit($TimeoutSeconds * 1000)) {
            try { $p.Kill() } catch { }
            try { [void]$p.WaitForExit(2500) } catch { }
            return @{ ok = $false; text = "timeout after ${TimeoutSeconds}s" }
        }
        $text = ''
        if (Test-Path -LiteralPath $out) { $text += [IO.File]::ReadAllText($out) }
        if (Test-Path -LiteralPath $err) { $text += ' ' + [IO.File]::ReadAllText($err) }
        $text = ($text -replace '\s+', ' ').Trim()
        # PS 5.1 Start-Process -PassThru can report a null ExitCode for very
        # short-lived console tools; warp-cli prints "Success" on success.
        $ok = ($p.ExitCode -eq 0) -or ($text -match '\bSuccess\b')
        return @{ ok = $ok; text = $text }
    } catch {
        return @{ ok = $false; text = ($_.Exception.Message -replace '\s+', ' ') }
    } finally {
        Remove-Item -LiteralPath $out, $err -Force -ErrorAction SilentlyContinue
    }
}

function Get-WarpEgress {
    # returns the trace only when traffic really leaves through WARP (warp=on)
    param([int]$WaitSeconds = 0)
    $deadline = (Get-Date).AddSeconds($WaitSeconds)
    while ($true) {
        $t = Get-Trace
        if ($t.warp -eq 'on' -and $t.ip -ne 'unknown') { return $t }
        if ((Get-Date) -ge $deadline) { return $t }
        Start-Sleep -Seconds 2
    }
}

function Show-RotationToast {
    param([string]$Title = 'WARP rotated', [string]$Line1 = '', [string]$Line2 = '')
    try {
        [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
        [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null
        $xml = New-Object Windows.Data.Xml.Dom.XmlDocument
        $safe = { param($s) ([string]$s -replace '[<>&]', '') }
        $body = "<text>$(& $safe $Title)</text>"
        if ($Line1) { $body += "<text>$(& $safe $Line1)</text>" }
        if ($Line2) { $body += "<text>$(& $safe $Line2)</text>" }
        $xml.LoadXml("<toast><visual><binding template='ToastGeneric'>$body</binding></visual></toast>")
        $toast = [Windows.UI.Notifications.ToastNotification]::new($xml)
        $appId = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'
        [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($appId).Show($toast)
    } catch { }
}

function Invoke-Rotate {
    param([switch]$AutoContinue, [int]$RetryDelaySeconds = 3)

    if ($DryRun) { Write-Log '[dry-run] would rotate WARP in place.' 'Yellow'; return }

    # how many SAME EDGE rolls to try before giving up (settings.json: max_rotate_attempts)
    $maxAttempts = 4
    if (Get-Command 'Get-WarpContinueSettings' -ErrorAction SilentlyContinue) {
        try {
            $cfg = Get-WarpContinueSettings -Path $SettingsFile
            if ($cfg -and $cfg.max_rotate_attempts) { $maxAttempts = [int]$cfg.max_rotate_attempts }
        } catch { }
    }
    if ($maxAttempts -lt 1) { $maxAttempts = 1 }
    if ($maxAttempts -gt 8) { $maxAttempts = 8 }

    # A real egress baseline must come from a WARP-routed trace. Reading the
    # raw ISP IP here is what made a dead WARP look like a successful rotation.
    $tb      = Get-Trace
    $before  = if ($tb.warp -eq 'on' -and $tb.ip -ne 'unknown') { $tb.ip } else { 'warp-off' }
    if ($before -eq 'warp-off') {
        Write-Log ("WARP is not routing before rotation (trace ip {0}); rotate will re-register it." -f $tb.ip) 'Yellow'
    }
    $after   = 'warp-off'
    $changed = 'same edge'
    $attempt = 0
    $task    = Get-ScheduledTask -TaskName $RotateTask -ErrorAction SilentlyContinue

    while ($attempt -lt $maxAttempts) {
        $attempt++
        if ($attempt -gt 1) {
            Write-Log ("same edge -> re-rolling WARP (attempt {0}/{1})..." -f $attempt, $maxAttempts) 'Yellow'
            if ($RetryDelaySeconds -gt 0) { Start-Sleep -Seconds $RetryDelaySeconds }
        }

        if ($task) {
            Write-Log "rotating WARP via task '$RotateTask'..." 'Cyan'
            $started = Get-Date
            $startedOk = $true
            try { Start-ScheduledTask -TaskName $RotateTask -ErrorAction Stop }
            catch {
                $startedOk = $false
                Write-Log ("could not start task: {0}" -f $_.Exception.Message) 'Red'
            }

            if ($startedOk) {
                # Completion is tracked by state transition alone: wait for the
                # task to enter Running, then wait for it to leave Running.
                # (Get-ScheduledTaskInfo.LastRunTime proved unreliable on some
                # builds - it returned future timestamps - so it is not used here.)
                $deadline = $started.AddSeconds(190)
                $grace    = $started.AddSeconds(15)
                $t = $null
                $ran = $false
                while ((Get-Date) -lt $deadline) {
                    Start-Sleep -Milliseconds 700
                    $t = Get-ScheduledTask -TaskName $RotateTask -ErrorAction SilentlyContinue
                    if (-not $t) { break }
                    if ($t.State -eq 'Running') { $ran = $true }
                    elseif ($ran) { break }              # started, then finished
                    elseif ((Get-Date) -gt $grace) { break }   # never started
                }
                $state  = if ($t) { $t.State } else { 'missing' }
                $result = ''
                if ($state -eq 'Running') {
                    # a wedged warp-cli call can leave the task Running forever
                    # (MultipleInstances=IgnoreNew would then swallow every
                    # retry). Stop it so the next attempt can start cleanly.
                    try { Stop-ScheduledTask -TaskName $RotateTask -ErrorAction Stop } catch { }
                    Write-Log 'rotate task still running after 190s; stopped it.' 'Red'
                } elseif ($ran) {
                    $info = Get-ScheduledTaskInfo -TaskName $RotateTask -ErrorAction SilentlyContinue
                    if ($info) { $result = $info.LastTaskResult }
                    Write-Log ("rotate task finished ({0}, exit {1})." -f $state, $result) 'Cyan'
                } else {
                    Write-Log ("rotate task did not start within 15s ({0})." -f $state) 'Red'
                }
            }
        } else {
            Write-Log "task '$RotateTask' not found; rotating with one UAC prompt..." 'Yellow'
            try {
                Start-Process powershell.exe -Verb RunAs -Wait `
                    -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$RotateScript`""
            } catch {
                Write-Log ("elevated rotation failed: {0}" -f $_.Exception.Message) 'Red'
            }
        }

        # WARP can take a few seconds to pass traffic after connect. Only a
        # trace with warp=on is a real egress IP; anything else is a failure.
        $ta = Get-WarpEgress -WaitSeconds 10
        if ($ta.warp -ne 'on') {
            # registration may be missing: a connect from the user session can
            # restore the tunnel without another elevation prompt
            $rc = Invoke-WarpCli -CliArgs @('connect') -TimeoutSeconds 12
            Write-Log ("WARP not routing after rotate; connect request {0}." -f $(if ($rc.ok) { 'sent' } else { 'failed: ' + $rc.text })) 'Yellow'
            if ($rc.ok) { $ta = Get-WarpEgress -WaitSeconds 15 }
        }
        $warpOn = ($ta.warp -eq 'on' -and $ta.ip -ne 'unknown')
        $after  = if ($ta.ip -ne 'unknown') { $ta.ip } else { 'unknown' }
        if (-not $warpOn) {
            $changed = if ($after -eq 'unknown') { 'unknown' } else { 'warp-off' }
        } elseif ($before -eq 'warp-off') {
            $changed = 'ROTATED'
        } elseif ($after -ne $before) {
            $changed = 'ROTATED'
        } else {
            $changed = 'same edge'
        }
        Write-Log ("egress {0} -> {1}  [{2}]  attempt {3}/{4}" -f $before, $after, $changed, $attempt, $maxAttempts) $(if ($changed -eq 'ROTATED') { 'Green' } else { 'Yellow' })
        if ($changed -eq 'ROTATED' -or $changed -eq 'warp-off') { break }
    }

    # One stable marker line for the dashboard (warp-dashboard.ps1 parses this).
    Write-Log ("rotation result: {0} after {1} attempt(s) [{2} -> {3}]" -f $changed, $attempt, $before, $after) $(if ($changed -eq 'ROTATED') { 'Green' } else { 'Red' })

    if ($changed -eq 'ROTATED') {
        $extra = if ($attempt -gt 1) { "new IP on attempt $attempt of $maxAttempts" } else { '' }
        Show-RotationToast -Title 'WARP rotated' -Line1 ("{0} -> {1}" -f $before, $after) -Line2 $extra
        if ($AutoContinue -and (Get-Command 'Send-WarpContinuePrompt' -ErrorAction SilentlyContinue)) {
            try {
                $cont = Send-WarpContinuePrompt -SettingsPath $SettingsFile
                if ($cont.Ok) {
                    Write-Log ("auto-continue: typed '{0}' into '{1}'" -f $cont.Prompt, $cont.Title) 'Green'
                } elseif ($cont.Reason -and $cont.Reason -ne 'disabled') {
                    Write-Log ("auto-continue: {0}" -f $cont.Reason) 'Yellow'
                }
            } catch {
                Write-Log ("auto-continue error: {0}" -f $_.Exception.Message) 'Yellow'
            }
        }
    } elseif ($changed -eq 'unknown') {
        Write-Log 'rotation failed: egress IP could not be read after WARP reconnect.' 'Red'
        Show-RotationToast -Title 'WARP rotation failed' -Line1 ("egress IP unreachable after $attempt attempt(s)") -Line2 'Open the dashboard and check WARP status'
    } elseif ($changed -eq 'warp-off') {
        Write-Log ("rotation failed: WARP is not connected after {0} attempt(s) (egress {1} is not WARP). Run ROTATE NOW to re-register." -f $attempt, $after) 'Red'
        Show-RotationToast -Title 'WARP not connected' -Line1 ("rotation left WARP off; egress stayed on {0}" -f $after) -Line2 'Run ROTATE NOW or check the dashboard'
    } else {
        Write-Log ("still same edge after {0} attempt(s); WARP free pool kept returning {1}." -f $attempt, $before) 'Red'
        Show-RotationToast -Title 'Still same edge' -Line1 ("WARP returned {0} {1} time(s) in a row" -f $before, $attempt) -Line2 'Try again later or toggle WARP manually'
    }
}

# ---- main ---------------------------------------------------------------
$offset = (Get-Item $LogPath).Length    # ignore all history; watch new bytes only
Write-Log "watching $LogPath from offset $offset$(if ($DryRun) { '  [dry-run]' })" 'White'

$lastRotate        = [datetime]::MinValue
$lastRotateSession = $null
$rotateTimes       = @()
$nextUpdateCheck   = (Get-Date).AddSeconds(4)

while ($true) {
    Start-Sleep -Milliseconds 1500

    # ---- signed auto-update check + anonymous heartbeat ------------------
    # Runs at start and then roughly every 12h. Failures are swallowed so an
    # offline or unreachable manifest can never disturb the watch loop.
    if ((Get-Date) -ge $nextUpdateCheck) {
        $nextUpdateCheck = (Get-Date).AddHours(12).AddMinutes((Get-Random -Minimum 0 -Maximum 21))
        if (Get-Command 'Check-WarpUpdate' -ErrorAction SilentlyContinue) {
            try {
                $u = Check-WarpUpdate -BaseDir $here -AutoApply
                if ($u -and ($u.Result -eq 'available' -or $u.Result -eq 'heal')) {
                    Write-Log ("update {0} found; applying via WarpUpdateApply." -f $u.TargetVersion) 'Cyan'
                }
                Send-WarpTelemetry -Event 'heartbeat' -BaseDir $here
            } catch { }
        }
    }

    # ---- manual trigger (the /rotate button) ----------------------------
    if (Test-Path $TriggerFile) {
        Remove-Item $TriggerFile -Force -ErrorAction SilentlyContinue
        $now = Get-Date
        $rotateTimes = @($rotateTimes | Where-Object { ($now - $_).TotalHours -lt 1 })
        if ($rotateTimes.Count -ge $MaxPerHour) {
            Write-Log "manual rotate refused: $MaxPerHour/hour cap reached." 'Red'
            continue
        }
        $rotateTimes += $now
        $lastRotate = $now
        $lastRotateSession = $null
        Write-Log 'MANUAL ROTATE requested.' 'Cyan'
        if ($ManualDelaySeconds -gt 0 -and -not $DryRun) { Start-Sleep -Seconds $ManualDelaySeconds }
        Invoke-Rotate
        Write-Log 'done; still watching.' 'Green'
        continue
    }

    # ---- automatic trigger (free-usage limit in the log) ----------------
    # Get-NewLogChunk advances $offset past everything it returns, so a line
    # that hits a gate (cooldown, hourly cap) is consumed exactly once and
    # can never re-fire on a later pass.
    $chunk = Get-NewLogChunk -Offset ([ref]$offset)
    if (-not $chunk) { continue }
    if ($chunk -notmatch $TriggerPattern) { continue }

    $m = [regex]::Matches($chunk, 'session\.id=(ses_[A-Za-z0-9]+)|sessionID=(ses_[A-Za-z0-9]+)')
    $sid = $null
    if ($m.Count) {
        $last = $m[$m.Count - 1]
        $sid = if ($last.Groups[1].Value) { $last.Groups[1].Value } else { $last.Groups[2].Value }
    }

    $now = Get-Date
    $sameSession = ($sid -and $sid -eq $lastRotateSession)
    $inCooldown  = (($now - $lastRotate).TotalMinutes -lt $CooldownMinutes)

    if ($inCooldown -and ($sameSession -or -not $sid)) {
        Write-Log "limit hit inside cooldown; ignoring (session $sid)" 'Yellow'
        continue
    }
    if ($inCooldown) {
        Write-Log "new session $sid still limited - rotating again despite cooldown" 'Yellow'
    }

    $rotateTimes = @($rotateTimes | Where-Object { ($now - $_).TotalHours -lt 1 })
    if ($rotateTimes.Count -ge $MaxPerHour) {
        Write-Log "already $($rotateTimes.Count) rotations this hour; not rotating (cap $MaxPerHour/h)" 'Red'
        $lastRotate = $now
        continue
    }

    $lastRotate = $now
    $lastRotateSession = $sid
    $rotateTimes += $now
    Write-Log "FREE LIMIT REACHED (session $sid). rotating WARP in place..." 'Red'
    Invoke-Rotate -AutoContinue
    Write-Log 'done; still watching.' 'Green'
}
