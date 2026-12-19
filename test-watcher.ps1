$ErrorActionPreference = 'Stop'
$T = Join-Path $PSScriptRoot 'sandbox'
if (Test-Path $T) { Remove-Item $T -Recurse -Force }
New-Item -ItemType Directory -Force $T | Out-Null
Copy-Item (Join-Path $PSScriptRoot 'src\warp-autoreset.ps1') (Join-Path $T 'warp-autoreset.ps1')

$results = @()
function Check {
    param([string]$Name, [bool]$Ok, [string]$Detail = '')
    $script:results += [pscustomobject]@{ Test = $Name; Pass = $Ok; Detail = $Detail }
    Write-Host ("[{0}] {1} {2}" -f $(if ($Ok) { 'PASS' } else { 'FAIL' }), $Name, $Detail)
}
function Start-Watcher {
    param([string]$Log, [string]$State, [int]$Cooldown, [int]$Max)
    $args = "-NoProfile -ExecutionPolicy Bypass -File `"$T\warp-autoreset.ps1`" -DryRun -CooldownMinutes $Cooldown -MaxPerHour $Max -ManualDelaySeconds 0 -MutexName `"Local\WarpAutoResetSandbox`" -LogPath `"$Log`" -StateDir `"$State`""
    $p = Start-Process powershell.exe -WindowStyle Hidden -ArgumentList $args -PassThru
    Start-Sleep -Milliseconds 2500
    return $p
}
function Count-Pat {
    param([string]$File, [string]$Pattern)
    if (-not (Test-Path $File)) { return 0 }
    return @(Select-String -LiteralPath $File -Pattern $Pattern -SimpleMatch).Count
}
function Add-Line {
    param([string]$Log, [string]$Text)
    Add-Content -LiteralPath $Log -Value $Text -Encoding UTF8
}
function Trigger-Line {
    param([string]$Sid)
    'timestamp=2026-12-19T00:00:01.000Z level=ERROR run=test message="Free usage limit reached. Connect a provider or subscribe to OpenCode Go to continue." session.id=' + $Sid
}

# ---------------- Test 1: gating logic ----------------
$log1 = Join-Path $T 'fake1.log'; $st1 = Join-Path $T 'state1'
Set-Content -LiteralPath $log1 -Value 'base line one' -Encoding UTF8
$p1 = Start-Watcher -Log $log1 -State $st1 -Cooldown 2 -Max 3
$sl1 = Join-Path $st1 'watcher.log'

Check 'T1.1 watcher starts and logs offset' ((Count-Pat $sl1 'watching') -eq 1)

Add-Line $log1 'timestamp=x level=INFO message="nothing to see"'
Start-Sleep -Seconds 3
Check 'T1.2 non-trigger line ignored' ((Count-Pat $sl1 'FREE LIMIT REACHED') -eq 0)

Add-Line $log1 (Trigger-Line 'ses_AAA')
Start-Sleep -Seconds 4
Check 'T1.3 first trigger rotates (AAA)' ((Count-Pat $sl1 'FREE LIMIT REACHED (session ses_AAA)') -eq 1 -and (Count-Pat $sl1 '[dry-run] would rotate') -eq 1)

Add-Line $log1 (Trigger-Line 'ses_AAA')
Start-Sleep -Seconds 4
$ign1 = Count-Pat $sl1 'limit hit inside cooldown; ignoring (session ses_AAA)'
Start-Sleep -Seconds 3
$ign2 = Count-Pat $sl1 'limit hit inside cooldown; ignoring (session ses_AAA)'
Check 'T1.4 same-session cooldown ignore fires once (offset fix)' ($ign1 -eq 1 -and $ign2 -eq 1)

Add-Line $log1 (Trigger-Line 'ses_BBB')
Start-Sleep -Seconds 4
Check 'T1.5 new session rotates despite cooldown' ((Count-Pat $sl1 'new session ses_BBB still limited') -eq 1 -and (Count-Pat $sl1 'FREE LIMIT REACHED (session ses_BBB)') -eq 1)

Add-Line $log1 (Trigger-Line 'ses_CCC')
Start-Sleep -Seconds 4
Check 'T1.6 third rotation allowed under cap' ((Count-Pat $sl1 'FREE LIMIT REACHED (session ses_CCC)') -eq 1)

Add-Line $log1 (Trigger-Line 'ses_DDD')
Start-Sleep -Seconds 4
$cap1 = Count-Pat $sl1 'already 3 rotations this hour; not rotating (cap 3/h)'
Start-Sleep -Seconds 3
$cap2 = Count-Pat $sl1 'already 3 rotations this hour; not rotating (cap 3/h)'
Check 'T1.7 hourly cap blocks and logs once' ($cap1 -eq 1 -and $cap2 -eq 1 -and (Count-Pat $sl1 'FREE LIMIT REACHED (session ses_DDD)') -eq 0)

# manual trigger while capped
Set-Content -LiteralPath (Join-Path $st1 'rotate-now.trigger') -Value 'test' -Encoding UTF8
Start-Sleep -Seconds 3
Check 'T1.8 manual refused at cap, token consumed' ((Count-Pat $sl1 'manual rotate refused: 3/hour cap reached') -eq 1 -and -not (Test-Path (Join-Path $st1 'rotate-now.trigger')))

Stop-Process -Id $p1.Id -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 800

# ---------------- Test 2: manual path + truncation ----------------
$log2 = Join-Path $T 'fake2.log'; $st2 = Join-Path $T 'state2'
Set-Content -LiteralPath $log2 -Value 'base line two' -Encoding UTF8
$p2 = Start-Watcher -Log $log2 -State $st2 -Cooldown 0 -Max 6
$sl2 = Join-Path $st2 'watcher.log'

Set-Content -LiteralPath (Join-Path $st2 'rotate-now.trigger') -Value 'test' -Encoding UTF8
Start-Sleep -Seconds 4
Check 'T2.1 manual trigger rotates, token consumed' ((Count-Pat $sl2 'MANUAL ROTATE requested') -eq 1 -and (Count-Pat $sl2 '[dry-run] would rotate') -eq 1 -and -not (Test-Path (Join-Path $st2 'rotate-now.trigger')))

# truncate the log (simulates OpenCode rotating/truncating its log)
Set-Content -LiteralPath $log2 -Value 't' -Encoding UTF8
Start-Sleep -Milliseconds 2200
Add-Line $log2 (Trigger-Line 'ses_T1')
Start-Sleep -Seconds 4
Check 'T2.2 truncated log resets offset and still triggers' ((Count-Pat $sl2 'FREE LIMIT REACHED (session ses_T1)') -eq 1)

Stop-Process -Id $p2.Id -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 500

# cleanup any sandbox watcher stragglers
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
    Where-Object { $_.CommandLine -match 'warp-fix\\sandbox\\warp-autoreset\.ps1' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }

Write-Host ''
$fail = @($results | Where-Object { -not $_.Pass })
Write-Host ("RESULT: {0}/{1} passed" -f ($results.Count - $fail.Count), $results.Count)
if ($fail.Count) { $fail | Format-Table -AutoSize | Out-String | Write-Host }
Write-Host '--- state1 log ---'
Get-Content $sl1 -ErrorAction SilentlyContinue
Write-Host '--- state2 log ---'
Get-Content $sl2 -ErrorAction SilentlyContinue
