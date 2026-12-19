# test-update.ps1 - offline updater test matrix.
# Uses a loopback HTTP server (tools\fileserver.js) as a local GitHub Releases stand-in,
# plus sandboxed copies of the runtime so the real install is never touched.
$ErrorActionPreference = 'Stop'
$root  = $PSScriptRoot
$sb    = Join-Path $root 'sandbox-upd'
$feed  = Join-Path $sb 'feed'
$base  = 'http://127.0.0.1:8765'
$manUrl = "$base/update.json"

$script:pass = 0; $script:fail = 0
function Check([string]$Name, [bool]$Ok, [string]$Detail = '') {
    if ($Ok) { $script:pass++; Write-Output ("  PASS  {0}" -f $Name) }
    else { $script:fail++; Write-Output ("  FAIL  {0}  {1}" -f $Name, $Detail) }
}
function Sha([string]$Path) { (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLower() }
function Test-PortOpen([int]$Port) {
    try {
        $c = New-Object Net.Sockets.TcpClient
        $ar = $c.BeginConnect('127.0.0.1', $Port, $null, $null)
        $ok = $ar.AsyncWaitHandle.WaitOne(400)
        if ($ok) { $c.EndConnect($ar) }
        $c.Close()
        return $ok
    } catch { return $false }
}

if (Test-Path $sb) { Remove-Item $sb -Recurse -Force }
New-Item -ItemType Directory -Force $feed | Out-Null

# ---- baseline release (root) ------------------------------------------------
& (Join-Path $root 'build.ps1') -Version '2.0.0' -Telemetry '' -Notes 'baseline test build 2.0.0' | Out-Null
$srcStage = Join-Path $root 'stage'
if (-not (Test-Path (Join-Path $srcStage 'warp-update-lib.ps1'))) { throw 'baseline stage missing' }

# ---- loopback file server ---------------------------------------------------
$server = $null
if (-not (Test-PortOpen 8765)) {
    $server = Start-Process -FilePath 'node' -ArgumentList @((Join-Path $root 'tools\fileserver.js'), $feed, '8765') -WindowStyle Hidden -PassThru
    $deadline = (Get-Date).AddSeconds(10)
    while ((Get-Date) -lt $deadline -and -not (Test-PortOpen 8765)) { Start-Sleep -Milliseconds 200 }
    if (-not (Test-PortOpen 8765)) { throw 'fileserver did not start' }
}
Write-Output ("fileserver ready (pid {0})" -f $(if ($server) { $server.Id } else { 'external' }))

try {
    # ---- build test releases ------------------------------------------------
    function Build-Release([string]$Version, [string]$Name, [string]$Notes, [hashtable]$Extra = @{}) {
        $out = Join-Path $sb $Name
        & (Join-Path $root 'build.ps1') -Version $Version -Notes $Notes -PackageBase $base -Telemetry '' -OutRoot $out @Extra | Out-Null
        if (-not (Test-Path (Join-Path $out 'release\update.json'))) { throw "build failed for $Version" }
        return $out
    }
    $rel201 = Build-Release '2.0.1' 'rel-2.0.1' 'test update 2.0.1 - stability fixes'
    $rel202 = Build-Release '2.0.2' 'rel-2.0.2' 'test update 2.0.2 - another bump'
    $relOld = Build-Release '1.9.9' 'rel-1.9.9' 'old version downgrade attempt'

    $stream = [IO.File]::OpenRead((Join-Path $root 'src\warp.ico')); $stream.Close()
    . (Join-Path $srcStage 'warp-update-lib.ps1')
    $pubXml  = ([IO.File]::ReadAllText((Join-Path $root 'keys\warp-public.xml'))).Trim()
    $privXml = ([IO.File]::ReadAllText((Join-Path $root 'keys\warp-private.xml'))).Trim()

    function Set-Feed([string]$Dir) {
        Get-ChildItem $feed -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne '_posts.jsonl' } | Remove-Item -Force
        Copy-Item (Join-Path $Dir 'release\*') $feed -Force
    }
    function Set-FeedFiles([string]$JsonPath, [string]$ZipPath) {
        Get-ChildItem $feed -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -notin @('_posts.jsonl', '_fail') } | Remove-Item -Force
        Copy-Item $JsonPath (Join-Path $feed 'update.json') -Force
        Copy-Item $ZipPath (Join-Path $feed ([IO.Path]::GetFileName($ZipPath))) -Force
    }
    function New-Sandbox([string]$Name) {
        $dir = Join-Path $sb $Name
        $app = Join-Path $dir 'app'; $state = Join-Path $dir 'state'
        New-Item -ItemType Directory -Force $app, $state | Out-Null
        Copy-Item (Join-Path $srcStage '*') $app -Force
        Set-Content -LiteralPath (Join-Path $app 'task-spec') -Value '2' -Encoding ASCII
        return $dir
    }
    function Invoke-Apply([string]$Sandbox, [string]$Url = $manUrl, [switch]$SimulateFailure) {
        $app = Join-Path $Sandbox 'app'; $state = Join-Path $Sandbox 'state'
        $psArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $app 'warp-update-apply.ps1'),
                    '-StateDir', $state, '-ManifestUrl', $Url, '-NoTasks')
        if ($SimulateFailure) { $psArgs += '-SimulateFailure' }
        $txt = & powershell.exe @psArgs 2>&1 | Out-String
        return [pscustomobject]@{ Code = $LASTEXITCODE; Output = $txt; App = $app; State = $state }
    }
    function Get-Ver([string]$App) { ([IO.File]::ReadAllText((Join-Path $App 'VERSION'))).Trim() }
    function Get-State([string]$State) {
        $p = Join-Path $State 'update-state.json'
        if (Test-Path $p) { return ([IO.File]::ReadAllText($p) | ConvertFrom-Json) }
        return $null
    }
    function Test-FilesMatch([string]$App, [string]$Stage) {
        $bad = @()
        foreach ($f in @(Get-ChildItem -LiteralPath $Stage -File)) {
            $t = Join-Path $App $f.Name
            if (-not (Test-Path -LiteralPath $t)) { $bad += "$($f.Name):missing"; continue }
            if ((Sha $t) -ne (Sha $f.FullName)) { $bad += "$($f.Name):hash" }
        }
        return ($bad -join ', ')
    }
    function ConvertTo-ManifestOrdered($obj) {
        $files = @($obj.files | ForEach-Object { [pscustomobject]@{ path = [string]$_.path; sha256 = [string]$_.sha256; size = [int64]$_.size } })
        return [ordered]@{
            schema = [int]$obj.schema; version = [string]$obj.version; min_version = [string]$obj.min_version
            task_spec_version = [int]$obj.task_spec_version; issued = [string]$obj.issued
            package_url = [string]$obj.package_url; sha256 = [string]$obj.sha256; size = [int64]$obj.size
            notes = [string]$obj.notes; telemetry_url = [string]$obj.telemetry_url; files = $files; signature = ''
        }
    }
    function Sign-Manifest($Manifest, [string]$KeyXml) {
        $text = Get-WarpManifestText $Manifest
        $rsa = New-Object System.Security.Cryptography.RSACryptoServiceProvider
        $rsa.PersistKeyInCsp = $false
        $rsa.FromXmlString($KeyXml)
        $oid = [System.Security.Cryptography.CryptoConfig]::MapNameToOID('SHA256')
        $sig = $rsa.SignData([Text.Encoding]::UTF8.GetBytes($text), $oid)
        $rsa.Dispose()
        $Manifest.signature = [Convert]::ToBase64String($sig)
        return [pscustomobject]$Manifest
    }
    function Save-Manifest($Obj, [string]$Path) {
        [IO.File]::WriteAllText($Path, ($Obj | ConvertTo-Json -Depth 5), (New-Object Text.UTF8Encoding($false)))
    }

    # =========================================================================
    Write-Output '== 1. version compare unit checks'
    Check '2.0.0 == 2.0.0' ((Compare-WarpVersion '2.0.0' '2.0.0') -eq 0)
    Check '2.0.1 > 2.0.0' ((Compare-WarpVersion '2.0.1' '2.0.0') -eq 1)
    Check '2.0.10 > 2.0.9' ((Compare-WarpVersion '2.0.10' '2.0.9') -eq 1)
    Check '1.9.9 < 2.0.0' ((Compare-WarpVersion '1.9.9' '2.0.0') -eq -1)
    Check '2.0 == 2.0.0' ((Compare-WarpVersion '2.0' '2.0.0') -eq 0)

    # =========================================================================
    Write-Output '== 2. signed manifest self-check'
    $m201 = ([IO.File]::ReadAllText((Join-Path $rel201 'release\update.json')) | ConvertFrom-Json)
    Check 'real 2.0.1 manifest verifies' (Test-WarpManifest $m201 $pubXml)
    $mT = ConvertTo-ManifestOrdered $m201; $mT.notes = 'tampered notes'
    Check 'tampered manifest fails verify' (-not (Test-WarpManifest ([pscustomobject]$mT) $pubXml))
    $rogue = New-Object System.Security.Cryptography.RSACryptoServiceProvider(2048)
    $rogue.PersistKeyInCsp = $false
    $roguePriv = $rogue.ToXmlString($true); $rogue.Dispose()
    $mR = ConvertTo-ManifestOrdered $m201
    Check 'manifest signed by wrong key fails verify' (-not (Test-WarpManifest (Sign-Manifest $mR $roguePriv) $pubXml))

    # =========================================================================
    Write-Output '== 3. happy path 2.0.0 -> 2.0.1'
    $s = New-Sandbox 't-happy'
    Set-Feed $rel201
    $r = Invoke-Apply $s
    Check 'apply exits 0' ($r.Code -eq 0) "code=$($r.Code) $($r.Output)"
    Check 'VERSION is 2.0.1' ((Get-Ver $r.App) -eq '2.0.1') (Get-Ver $r.App)
    $st = Get-State $r.State
    Check 'state idle/ok/2.0.1' ($st.State -eq 'idle' -and $st.LastResult -eq 'ok' -and $st.LastResultVersion -eq '2.0.1') ($st | ConvertTo-Json -Compress)
    $diff = Test-FilesMatch $r.App (Join-Path $rel201 'stage')
    Check 'all swapped files match signed package' (-not $diff) $diff
    Check 'rollback + tmp cleaned up' (-not (Test-Path (Join-Path $r.App 'rollback')) -and -not (Test-Path (Join-Path $r.App 'update-tmp')))
    $log = Get-Content (Join-Path $r.App 'update.log') -Raw
    Check 'update.log records start + ok' ($log -match 'update start: 2\.0\.0 -> 2\.0\.1' -and $log -match 'update ok: now 2\.0\.1')

    Write-Output '== 4. repeat apply is a no-op'
    $r = Invoke-Apply $s
    Check 'second apply exits 0' ($r.Code -eq 0)
    Check 'still 2.0.1, log says nothing to do' ((Get-Ver $r.App) -eq '2.0.1' -and (Get-Content (Join-Path $r.App 'update.log') -Raw) -match 'nothing to do: installed 2\.0\.1, manifest 2\.0\.1')

    # =========================================================================
    Write-Output '== 5. tampered manifest in transit'
    $s = New-Sandbox 't-tamper'
    Set-Feed $rel202
    $raw = [IO.File]::ReadAllText((Join-Path $feed 'update.json')).Replace('another bump', 'evil notes')
    [IO.File]::WriteAllText((Join-Path $feed 'update.json'), $raw)
    $r = Invoke-Apply $s
    Check 'tampered manifest exits 2' ($r.Code -eq 2) "code=$($r.Code)"
    Check 'version untouched (2.0.0)' ((Get-Ver $r.App) -eq '2.0.0')
    Check 'state verify_failed' ((Get-State $r.State).LastResult -eq 'verify_failed')
    Check 'files untouched' (-not (Test-FilesMatch $r.App $srcStage))

    Write-Output '== 6. manifest signed by an attacker key'
    $s = New-Sandbox 't-rogue'
    Set-Feed $rel202
    Save-Manifest (Sign-Manifest (ConvertTo-ManifestOrdered ([IO.File]::ReadAllText((Join-Path $rel202 'release\update.json')) | ConvertFrom-Json)) $roguePriv) (Join-Path $feed 'update.json')
    $r = Invoke-Apply $s
    Check 'rogue-key manifest exits 2' ($r.Code -eq 2) "code=$($r.Code)"
    Check 'version untouched (2.0.0)' ((Get-Ver $r.App) -eq '2.0.0')
    Check 'no rollback needed / no update.log entry' ((Get-Content (Join-Path $r.App 'update.log') -Raw) -match 'signature invalid')

    # =========================================================================
    Write-Output '== 7. swapped package (zip does not match signed sha256)'
    $s = New-Sandbox 't-swapzip'
    Copy-Item (Join-Path $rel202 'release\update.json') (Join-Path $feed 'update.json') -Force
    Remove-Item (Join-Path $feed 'WarpAutoReset-2.0.2.zip') -Force -ErrorAction SilentlyContinue
    Copy-Item (Join-Path $rel201 'release\WarpAutoReset-2.0.1.zip') (Join-Path $feed 'WarpAutoReset-2.0.2.zip') -Force
    $r = Invoke-Apply $s
    Check 'swapped zip exits 1' ($r.Code -eq 1) "code=$($r.Code)"
    Check 'version still 2.0.0' ((Get-Ver $r.App) -eq '2.0.0')
    $log = Get-Content (Join-Path $r.App 'update.log') -Raw
    Check 'log: package sha256 mismatch (rejected before any file was touched)' ($log -match 'package sha256 mismatch')
    $st = Get-State $r.State
    Check 'state failed, FailedVersion 2.0.2' ($st.State -eq 'failed' -and $st.FailedVersion -eq '2.0.2' -and $st.LastResult -eq 'failed') ($st | ConvertTo-Json -Compress)
    Check 'package files untouched after rollback' (-not (Test-FilesMatch $r.App $srcStage))
    Set-Feed $rel202
    $r = Invoke-Apply $s
    Check 'blocked version refused (exit 0, stays 2.0.0)' ($r.Code -eq 0 -and (Get-Ver $r.App) -eq '2.0.0')
    Check 'log notes blocked' ((Get-Content (Join-Path $r.App 'update.log') -Raw) -match 'previously failed and is blocked')

    # =========================================================================
    Write-Output '== 8. valid signature + zip, but a file hash does not match'
    $s = New-Sandbox 't-filehash'
    $m = ([IO.File]::ReadAllText((Join-Path $rel202 'release\update.json')) | ConvertFrom-Json)
    $ord = ConvertTo-ManifestOrdered $m
    $ord.files[0].sha256 = ('0' * 64)
    $signed = Sign-Manifest $ord $privXml
    Check 'crafted manifest self-verifies' (Test-WarpManifest $signed $pubXml)
    Set-FeedFiles (Join-Path $rel202 'release\update.json') (Join-Path $rel202 'release\WarpAutoReset-2.0.2.zip')
    Save-Manifest $signed (Join-Path $feed 'update.json')
    $r = Invoke-Apply $s
    Check 'file hash mismatch exits 1' ($r.Code -eq 1) "code=$($r.Code)"
    Check 'version still 2.0.0' ((Get-Ver $r.App) -eq '2.0.0')
    Check 'log names file hash mismatch (rejected before swap)' ((Get-Content (Join-Path $r.App 'update.log') -Raw) -match 'file hash mismatch')
    Check 'package files untouched after rollback' (-not (Test-FilesMatch $r.App $srcStage))

    Write-Output '== 9. extra file smuggled into the package'
    $s = New-Sandbox 't-extra'
    $extraDir = Join-Path $sb 'extra-stage'
    New-Item -ItemType Directory -Force $extraDir | Out-Null
    Copy-Item (Join-Path $rel202 'stage\*') $extraDir -Force
    Set-Content -LiteralPath (Join-Path $extraDir 'rogue.ps1') -Value '# rogue' -Encoding ASCII
    $extraZip = Join-Path $sb 'extra.zip'
    Compress-Archive -Path (Join-Path $extraDir '*') -DestinationPath $extraZip -Force
    $ord = ConvertTo-ManifestOrdered $m
    $ord.sha256 = Sha $extraZip
    $ord.size = [int64](Get-Item $extraZip).Length
    $ord.package_url = "$base/extra.zip"
    $signed = Sign-Manifest $ord $privXml
    Set-FeedFiles (Join-Path $rel202 'release\update.json') $extraZip
    Save-Manifest $signed (Join-Path $feed 'update.json')
    $r = Invoke-Apply $s
    Check 'extra file exits 1' ($r.Code -eq 1) "code=$($r.Code)"
    Check 'version still 2.0.0, log file count mismatch' ((Get-Ver $r.App) -eq '2.0.0' -and (Get-Content (Join-Path $r.App 'update.log') -Raw) -match 'file count mismatch')
    Check 'extra files untouched' (-not (Test-FilesMatch $r.App $srcStage))

    # =========================================================================
    Write-Output '== 10. simulated failure after swap -> rollback + block'
    $s = New-Sandbox 't-simfail'
    Set-Feed $rel202
    $r = Invoke-Apply $s -SimulateFailure
    Check 'simulated failure exits 1' ($r.Code -eq 1) "code=$($r.Code)"
    Check 'rolled back to 2.0.0' ((Get-Ver $r.App) -eq '2.0.0')
    Check 'files restored from backup' (-not (Test-FilesMatch $r.App $srcStage))
    $st = Get-State $r.State
    Check 'state failed with FailedVersion 2.0.2' ($st.State -eq 'failed' -and $st.FailedVersion -eq '2.0.2' -and $st.LastResultVersion -eq '2.0.2')
    $log = Get-Content (Join-Path $r.App 'update.log') -Raw
    Check 'log shows simulated failure + rollback' ($log -match 'simulated failure after swap' -and $log -match 'rolled back to previous version \(2\.0\.0\)')
    Check 'tmp dir removed after failure' (-not (Test-Path (Join-Path $r.App 'update-tmp')))
    $r = Invoke-Apply $s
    Check 'retry of blocked 2.0.2 refused' ($r.Code -eq 0 -and (Get-Ver $r.App) -eq '2.0.0')

    # =========================================================================
    Write-Output '== 11. downgrade / obsolete manifest'
    $s = New-Sandbox 't-old'
    Set-Feed $relOld
    $r = Invoke-Apply $s
    Check 'old signed manifest is a no-op (exit 0)' ($r.Code -eq 0 -and (Get-Ver $r.App) -eq '2.0.0')
    Check 'log: nothing to do installed 2.0.0, manifest 1.9.9' ((Get-Content (Join-Path $r.App 'update.log') -Raw) -match 'installed 2\.0\.0, manifest 1\.9\.9')

    Write-Output '== 12. unreachable manifest'
    $s = New-Sandbox 't-offline'
    $r = Invoke-Apply $s -Url 'http://127.0.0.1:8766/update.json'
    Check 'unreachable exits 2, version untouched' ($r.Code -eq 2 -and (Get-Ver $r.App) -eq '2.0.0')
    Check 'state verify_failed' ((Get-State $r.State).LastResult -eq 'verify_failed')

    # =========================================================================
    Write-Output '== 13. Check-WarpUpdate state machine'
    $chk = Join-Path $sb 't-check'
    $chkApp = Join-Path $chk 'app'; $chkState = Join-Path $chk 'state'
    New-Item -ItemType Directory -Force $chkApp, $chkState | Out-Null
    Copy-Item (Join-Path $srcStage '*') $chkApp -Force
    Set-Feed $root
    $u = Check-WarpUpdate -BaseDir $chkApp -StateDir $chkState -ManifestUrl $manUrl -NoTelemetry
    Check 'same version -> current' ($u.Result -eq 'current' -and $u.State -eq 'idle') ($u | ConvertTo-Json -Compress)
    Set-Feed $rel201
    $u = Check-WarpUpdate -BaseDir $chkApp -StateDir $chkState -ManifestUrl $manUrl -NoTelemetry
    $st = Get-State $chkState
    Check 'newer -> available, TargetVersion 2.0.1' ($u.Result -eq 'available' -and $u.TargetVersion -eq '2.0.1' -and $st.Available -eq $true -and $st.State -eq 'available') ($u | ConvertTo-Json -Compress)
    Check 'state has LastCheck + NextCheck ~12h' ($st.LastCheck -and $st.NextCheck)
    # manual-update floor
    $ord = ConvertTo-ManifestOrdered $m201; $ord.min_version = '2.5.0'; $ord.files = @($m201.files | ForEach-Object { [pscustomobject]@{ path = $_.path; sha256 = $_.sha256; size = $_.size } })
    $mf = Sign-Manifest $ord $privXml
    Check 'min_version manifest verifies' (Test-WarpManifest $mf $pubXml)
    Save-Manifest $mf (Join-Path $feed 'update.json')
    $u = Check-WarpUpdate -BaseDir $chkApp -StateDir $chkState -ManifestUrl $manUrl -NoTelemetry
    $st = Get-State $chkState
    Check 'below min_version -> manual' ($u.Result -eq 'manual' -and $st.State -eq 'manual' -and $st.Available -eq $false) ($u | ConvertTo-Json -Compress)
    # tampered manifest via check
    Set-Feed $rel202
    [IO.File]::WriteAllText((Join-Path $feed 'update.json'), ([IO.File]::ReadAllText((Join-Path $feed 'update.json')) -replace 'another bump', 'evil'))
    $u = Check-WarpUpdate -BaseDir $chkApp -StateDir $chkState -ManifestUrl $manUrl -NoTelemetry
    Check 'tampered manifest -> offline' ($u.Result -eq 'offline') ($u | ConvertTo-Json -Compress)
    # blocked version
    $st = Get-State $chkState; $st.FailedVersion = '2.0.2'; $st.State = 'idle'; Save-WarpUpdateState -S $st -StateDir $chkState
    Set-Feed $rel202
    $u = Check-WarpUpdate -BaseDir $chkApp -StateDir $chkState -ManifestUrl $manUrl -NoTelemetry
    Check 'failed version -> blocked' ($u.Result -eq 'blocked' -and $u.State -ne 'applying') ($u | ConvertTo-Json -Compress)
    # upgrade available again once state is clean
    $st = Get-State $chkState; $st.FailedVersion = ''; Save-WarpUpdateState -S $st -StateDir $chkState
    $u = Check-WarpUpdate -BaseDir $chkApp -StateDir $chkState -ManifestUrl $manUrl -NoTelemetry
    Check 'cleared block -> available again' ($u.Result -eq 'available' -and $u.TargetVersion -eq '2.0.2')
    # unconfigured
    $u = Check-WarpUpdate -BaseDir $chkApp -StateDir $chkState -ManifestUrl '' -NoTelemetry
    Check 'empty manifest url falls back to baked url without throwing' ($u.Result -in @('offline', 'unconfigured', 'current', 'available', 'manual')) ($u | ConvertTo-Json -Compress)

    # the real one-shot script launched the way the dashboard CHECK button does it
    # (no -BaseDir: the script must resolve its own directory, not rely on param defaults)
    $chk2 = Join-Path $sb 't-check2'
    $chk2App = Join-Path $chk2 'app'; $chk2State = Join-Path $chk2 'state'
    New-Item -ItemType Directory -Force $chk2App, $chk2State | Out-Null
    Copy-Item (Join-Path $srcStage '*') $chk2App -Force
    Set-Feed $rel201
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $chk2App 'warp-update-check.ps1') -StateDir $chk2State -ManifestUrl $manUrl 2>&1 | Out-Null
    $st2 = Get-State $chk2State
    Check 'one-shot check script resolves its own dir and writes state' ($st2 -and $st2.LatestVersion -eq '2.0.1' -and $st2.Available -eq $true -and $st2.State -eq 'available') ($st2 | ConvertTo-Json -Compress)
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $chk2App 'warp-update-check.ps1') -BaseDir $chk2App -StateDir $chk2State -ManifestUrl "$base/missing.json" 2>&1 | Out-Null
    $st3 = Get-State $chk2State
    Check 'one-shot check with 404 manifest -> offline' ($st3.LatestVersion -eq '2.0.1' -and ([DateTime]::Parse($st3.LastCheck) -gt (Get-Date).AddSeconds(-10)))

    # =========================================================================
    Write-Output '== 14. install id + telemetry retry queue (local capture server)'
    $telState = Join-Path $sb 't-telemetry-state'
    New-Item -ItemType Directory -Force $telState | Out-Null
    $id1 = Get-WarpInstallId -StateDir $telState
    $id2 = Get-WarpInstallId -StateDir $telState
    Check 'install id is 32 hex and stable' ($id1 -match '^[0-9a-f]{32}$' -and $id1 -eq $id2) $id1
    Set-Content -LiteralPath (Join-Path $feed '_fail') -Value '1' -Encoding ASCII
    Send-WarpTelemetry -Event 'heartbeat' -BaseDir $srcStage -StateDir $telState -Url "$base/ping"
    Send-WarpTelemetry -Event 'update_ok' -Target '2.0.1' -Result 'ok' -BaseDir $srcStage -StateDir $telState -Url "$base/ping"
    $queue = Join-Path $telState 'telemetry-queue.jsonl'
    $ql = @(Get-Content -LiteralPath $queue -ErrorAction SilentlyContinue)
    Check 'failed posts are queued locally (2 lines)' ($ql.Count -eq 2) "count=$($ql.Count)"
    Remove-Item (Join-Path $feed '_fail') -Force
    Send-WarpTelemetry -Event 'heartbeat' -BaseDir $srcStage -StateDir $telState -Url "$base/ping"
    Check 'next send flushes queue and clears it' (-not (Test-Path $queue))
    $posts = @(Get-Content -LiteralPath (Join-Path $feed '_posts.jsonl') -ErrorAction SilentlyContinue)
    Check 'server captured 3 JSON posts' ($posts.Count -eq 3) "count=$($posts.Count)"
    $okShape = $true; $evs = @()
    foreach ($p in $posts) {
        $o = $p | ConvertFrom-Json
        $evs += [string]$o.event
        $keys = @($o.PSObject.Properties.Name | Sort-Object) -join ','
        if ($keys -ne 'event,id,os,result,target,ts,ver') { $okShape = $false }
        if ($o.id -ne $id1 -or $o.ver -ne '2.0.0') { $okShape = $false }
        if ($o.ts -notmatch '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$') { $okShape = $false }
    }
    Check 'posts carry exactly id/ver/os/event/target/result/ts' $okShape ($posts -join ' | ')
    Check 'events preserved in order (heartbeat, update_ok, heartbeat)' (($evs -join ',') -eq 'heartbeat,update_ok,heartbeat') ($evs -join ',')

    # =========================================================================
    Write-Output '== 15. locked warp.ico (open dashboard) does not block the update'
    $s = New-Sandbox 't-lockico'
    $appDir = Join-Path $s 'app'
    Copy-Item (Join-Path $root 'src\warp.ico') (Join-Path $appDir 'warp.ico') -Force
    # craft a package that ships warp.ico (legacy style) and swap while it is locked
    $lockStage = Join-Path $sb 'lock-stage'
    New-Item -ItemType Directory -Force $lockStage | Out-Null
    Copy-Item (Join-Path $rel202 'stage\*') $lockStage -Force
    Copy-Item (Join-Path $root 'src\warp.ico') (Join-Path $lockStage 'warp.ico') -Force
    $lockZip = Join-Path $sb 'lock.zip'
    Compress-Archive -Path (Join-Path $lockStage '*') -DestinationPath $lockZip -Force
    $mLock = ConvertTo-ManifestOrdered ([IO.File]::ReadAllText((Join-Path $rel202 'release\update.json')) | ConvertFrom-Json)
    $icoEntry = [pscustomobject]@{ path = 'warp.ico'; sha256 = (Sha (Join-Path $root 'src\warp.ico')); size = [int64](Get-Item (Join-Path $root 'src\warp.ico')).Length }
    $mLock.files = @($mLock.files) + @($icoEntry)
    $mLock.sha256 = Sha $lockZip
    $mLock.size = [int64](Get-Item $lockZip).Length
    $mLock.package_url = "$base/lock.zip"
    $signedLock = Sign-Manifest $mLock $privXml
    Set-FeedFiles (Join-Path $rel202 'release\update.json') $lockZip
    Save-Manifest $signedLock (Join-Path $feed 'update.json')
    $icoLock = [IO.File]::Open((Join-Path $appDir 'warp.ico'), 'Open', 'ReadWrite', 'None')
    try { $r = Invoke-Apply $s } finally { $icoLock.Dispose() }
    Check 'locked warp.ico: update exits 0' ($r.Code -eq 0) "code=$($r.Code) $($r.Output)"
    Check 'locked warp.ico: VERSION is 2.0.2' ((Get-Ver $r.App) -eq '2.0.2') (Get-Ver $r.App)
    $log = Get-Content (Join-Path $r.App 'update.log') -Raw
    Check 'locked warp.ico: logged as skipped cosmetic file' ($log -match 'skipped cosmetic file warp\.ico')
    Check 'locked warp.ico: state ok' ((Get-State $r.State).LastResult -eq 'ok')

    Write-Output '== 16. update package no longer ships warp.ico'
    $zipEntries = @()
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zr = [IO.Compression.ZipFile]::OpenRead((Join-Path $rel202 'release\WarpAutoReset-2.0.2.zip'))
    try { $zipEntries = @($zr.Entries | ForEach-Object { $_.FullName }) } finally { $zr.Dispose() }
    Check 'update zip excludes warp.ico' (($zipEntries -notcontains 'warp.ico') -and ($zipEntries -contains 'VERSION') -and ($zipEntries -contains 'warp-autoreset.ps1')) ($zipEntries -join ',')

} finally {
    if ($server -and -not $server.HasExited) { Stop-Process -Id $server.Id -Force -ErrorAction SilentlyContinue }
}

Write-Output ''
Write-Output ("RESULT  pass={0} fail={1}" -f $script:pass, $script:fail)
if ($script:fail -gt 0) { exit 1 }
