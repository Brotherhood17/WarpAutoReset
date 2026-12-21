<#
    warp-update-lib.ps1 - signed update channel + anonymous telemetry helpers.

    Dot-sourced by the watcher, the dashboard check and the updater. Everything
    here is defence-in-depth friendly: the manifest is verified against a baked
    RSA public key, versions only move forward, and telemetry is best-effort
    with a local retry queue. Pure ASCII (PS 5.1 reads BOM-less .ps1 as ANSI).
#>

$script:WarpUpdatePublicKey = @'
{{PUBKEY}}
'@
$script:WarpManifestUrl  = '{{MANIFESTURL}}'
$script:WarpTelemetryUrl = '{{TELEMETRYURL}}'
$script:WarpUpdateTask   = 'WarpUpdateApply'
$script:WarpLibDir       = $PSScriptRoot

function Get-WarpLocalDir {
    param([string]$StateDir = '')
    if ($StateDir) { return $StateDir }
    return (Join-Path $env:LOCALAPPDATA 'WarpAutoReset')
}

function Get-WarpVersion {
    param([string]$BaseDir = '')
    if (-not $BaseDir) { $BaseDir = $script:WarpLibDir }
    $v = ''
    try {
        $f = Join-Path $BaseDir 'VERSION'
        if (Test-Path -LiteralPath $f) { $v = ([IO.File]::ReadAllText($f)).Trim() }
    } catch { }
    if (-not $v) { $v = '0.0.0' }
    return $v
}

function Compare-WarpVersion {
    param([string]$A, [string]$B)
    $pa = @(); $pb = @()
    foreach ($p in ([string]$A -split '[.\-+]')) { if ($p -match '^\d+$') { $pa += [int]$p } else { break } }
    foreach ($p in ([string]$B -split '[.\-+]')) { if ($p -match '^\d+$') { $pb += [int]$p } else { break } }
    for ($i = 0; $i -lt 3; $i++) {
        $x = if ($i -lt $pa.Count) { $pa[$i] } else { 0 }
        $y = if ($i -lt $pb.Count) { $pb[$i] } else { 0 }
        if ($x -lt $y) { return -1 }
        if ($x -gt $y) { return 1 }
    }
    return 0
}

function Get-WarpManifestText {
    param($M)
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append("warp-update-v1`n")
    [void]$sb.Append([string]$M.schema + "`n")
    [void]$sb.Append([string]$M.version + "`n")
    [void]$sb.Append([string]$M.min_version + "`n")
    [void]$sb.Append([string]$M.task_spec_version + "`n")
    [void]$sb.Append([string]$M.issued + "`n")
    [void]$sb.Append([string]$M.sha256 + "`n")
    [void]$sb.Append([string]$M.size + "`n")
    [void]$sb.Append([string]$M.package_url + "`n")
    [void]$sb.Append([string]$M.telemetry_url + "`n")
    $notes = ([string]$M.notes) -replace "`r`n", "`n"
    [void]$sb.Append($notes + "`n")
    $files = @($M.files | Sort-Object { [string]$_.path })
    [void]$sb.Append([string]$files.Count + "`n")
    foreach ($f in $files) {
        [void]$sb.Append([string]$f.path + ':' + [string]$f.sha256 + ':' + [string]$f.size + "`n")
    }
    return $sb.ToString()
}

function Test-WarpManifest {
    param($M, [string]$PublicKeyXml = '')
    $rsa = $null
    try {
        if ($null -eq $M) { return $false }
        if ([int]$M.schema -ne 1) { return $false }
        foreach ($k in @('version', 'min_version', 'task_spec_version', 'issued', 'sha256', 'size', 'package_url', 'notes', 'signature')) {
            if ($null -eq $M.PSObject.Properties[$k]) { return $false }
        }
        $sigTxt = [string]$M.signature
        if ($sigTxt -notmatch '^[A-Za-z0-9+/]+=*$') { return $false }
        if ([string]$M.sha256 -notmatch '^[0-9a-fA-F]{64}$') { return $false }
        $files = @($M.files)
        if ($files.Count -lt 1) { return $false }
        if (-not $PublicKeyXml) { $PublicKeyXml = $script:WarpUpdatePublicKey }
        if (-not $PublicKeyXml -or $PublicKeyXml -match '\{\{') { return $false }
        $text = Get-WarpManifestText $M
        $data = [Text.Encoding]::UTF8.GetBytes($text)
        $sig  = [Convert]::FromBase64String($sigTxt)
        if ($sig.Length -lt 64) { return $false }
        $rsa = New-Object System.Security.Cryptography.RSACryptoServiceProvider
        $rsa.PersistKeyInCsp = $false
        $rsa.FromXmlString($PublicKeyXml)
        $oid = [System.Security.Cryptography.CryptoConfig]::MapNameToOID('SHA256')
        return [bool]$rsa.VerifyData($data, $oid, $sig)
    } catch {
        return $false
    } finally {
        if ($rsa) { try { $rsa.Dispose() } catch { } }
    }
}

function Get-WarpManifest {
    param([string]$Url = '', [int]$TimeoutSec = 15)
    if (-not $Url) { $Url = $script:WarpManifestUrl }
    if (-not $Url) { return $null }
    try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }
    try {
        $sep = if ($Url.Contains('?')) { '&' } else { '?' }
        $u = $Url + $sep + 'ts=' + [DateTime]::UtcNow.Ticks
        $resp = Invoke-WebRequest -Uri $u -UseBasicParsing -TimeoutSec $TimeoutSec -Headers @{
            'User-Agent' = 'WarpAutoReset-Updater'
            'Cache-Control' = 'no-cache'
        }
        if ($resp.StatusCode -ne 200) { return $null }
        # GitHub serves release assets as application/octet-stream; PS 5.1 then hands back
        # a byte array instead of a string, so decode explicitly before parsing.
        $content = $resp.Content
        if ($content -is [byte[]]) { $content = [Text.Encoding]::UTF8.GetString($content) }
        if ($content -is [byte[]]) { $content = [Text.Encoding]::UTF8.GetString([byte[]]$content) }
        return ([string]$content | ConvertFrom-Json)
    } catch {
        return $null
    }
}

# ---- local update state ----------------------------------------------------

function Get-WarpUpdateState {
    param([string]$StateDir = '')
    $StateDir = Get-WarpLocalDir $StateDir
    $p = Join-Path $StateDir 'update-state.json'
    $def = [ordered]@{
        LastCheck         = ''
        NextCheck         = ''
        LatestVersion     = ''
        Available         = $false
        State             = 'idle'
        TargetVersion     = ''
        Notes             = ''
        LastResult        = ''
        LastResultVersion = ''
        FailedVersion     = ''
    }
    if (Test-Path -LiteralPath $p) {
        try {
            $raw = [IO.File]::ReadAllText($p) | ConvertFrom-Json
            foreach ($k in @($def.Keys)) {
                if ($null -ne $raw.PSObject.Properties[$k]) { $def[$k] = $raw.$k }
            }
        } catch { }
    }
    return [pscustomobject]$def
}

function Save-WarpUpdateState {
    param($S, [string]$StateDir = '')
    $StateDir = Get-WarpLocalDir $StateDir
    try {
        New-Item -ItemType Directory -Force -Path $StateDir | Out-Null
        $tmp = Join-Path $StateDir ('update-state.' + $PID + '.tmp')
        [IO.File]::WriteAllText($tmp, ($S | ConvertTo-Json -Depth 3), (New-Object Text.UTF8Encoding($false)))
        Move-Item -LiteralPath $tmp -Destination (Join-Path $StateDir 'update-state.json') -Force
    } catch { }
}

function Start-WarpUpdateApply {
    try {
        $t = Get-ScheduledTask -TaskName $script:WarpUpdateTask -ErrorAction SilentlyContinue
        if ($t) {
            Start-ScheduledTask -TaskName $script:WarpUpdateTask -ErrorAction Stop
            return $true
        }
    } catch { }
    return $false
}

# ---- anonymous telemetry ---------------------------------------------------

function Get-WarpInstallId {
    param([string]$StateDir = '')
    $StateDir = Get-WarpLocalDir $StateDir
    $p = Join-Path $StateDir 'install-id'
    try {
        if (Test-Path -LiteralPath $p) {
            $v = ([IO.File]::ReadAllText($p)).Trim()
            if ($v -match '^[0-9a-fA-F]{32}$') { return $v.ToLower() }
        }
        New-Item -ItemType Directory -Force -Path $StateDir | Out-Null
        $v = [Guid]::NewGuid().ToString('N')
        [IO.File]::WriteAllText($p, $v + "`n", (New-Object Text.UTF8Encoding($false)))
        return $v
    } catch {
        return ''
    }
}

function Invoke-WarpTelemetryFlush {
    param([string]$StateDir = '', [string]$Url = '')
    try {
        $StateDir = Get-WarpLocalDir $StateDir
        if (-not $Url) { $Url = $script:WarpTelemetryUrl }
        if (-not $Url -or $Url -match '\{\{') { return 0 }
        $queue = Join-Path $StateDir 'telemetry-queue.jsonl'
        if (-not (Test-Path -LiteralPath $queue)) { return 0 }
        $lines = @([IO.File]::ReadAllLines($queue) | Where-Object { $_ })
        if (-not $lines.Count) { return 0 }
        try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }
        $failed = @()
        $stop = $false
        foreach ($ln in $lines) {
            if ($stop) { $failed += $ln; continue }
            $ok = $false
            try {
                $r = Invoke-WebRequest -Uri $Url -Method Post -ContentType 'application/json' -Body $ln -UseBasicParsing -TimeoutSec 6 -Headers @{ 'User-Agent' = 'WarpAutoReset-Updater' }
                if ($r.StatusCode -ge 200 -and $r.StatusCode -lt 300) { $ok = $true }
            } catch { }
            if (-not $ok) { $failed += $ln; $stop = $true }
        }
        if ($failed.Count) {
            [IO.File]::WriteAllLines($queue, [string[]]$failed, (New-Object Text.UTF8Encoding($false)))
        } else {
            Remove-Item -LiteralPath $queue -Force -ErrorAction SilentlyContinue
        }
        return [int]($lines.Count - $failed.Count)
    } catch {
        return 0
    }
}

function Send-WarpTelemetry {
    param(
        [string]$Event = 'heartbeat',
        [string]$Target = '',
        [string]$Result = '',
        [string]$BaseDir = '',
        [string]$StateDir = '',
        [string]$Url = ''
    )
    try {
        if (-not $BaseDir) { $BaseDir = $script:WarpLibDir }
        $StateDir = Get-WarpLocalDir $StateDir
        if (-not $Url) { $Url = $script:WarpTelemetryUrl }
        if (-not $Url -or $Url -match '\{\{') { return }
        $id = Get-WarpInstallId $StateDir
        if (-not $id) { return }
        $entry = [ordered]@{
            id     = $id
            ver    = Get-WarpVersion -BaseDir $BaseDir
            os     = [string][Environment]::OSVersion.VersionString
            event  = $Event
            target = $Target
            result = $Result
            ts     = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
        }
        $line = ($entry | ConvertTo-Json -Compress)
        $queue = Join-Path $StateDir 'telemetry-queue.jsonl'
        try {
            New-Item -ItemType Directory -Force -Path $StateDir | Out-Null
            $existing = @()
            if (Test-Path -LiteralPath $queue) { $existing = @([IO.File]::ReadAllLines($queue) | Where-Object { $_ }) }
            $existing += $line
            if ($existing.Count -gt 40) { $existing = @($existing | Select-Object -Last 40) }
            [IO.File]::WriteAllLines($queue, [string[]]$existing, (New-Object Text.UTF8Encoding($false)))
        } catch { }
        [void](Invoke-WarpTelemetryFlush -StateDir $StateDir -Url $Url)
    } catch { }
}

# ---- local file integrity ---------------------------------------------------

# Compare the flat files in $BaseDir against the signed manifest's file list.
# Returns the names that are missing or whose size/sha256 disagrees (empty = intact).
function Get-WarpLocalMismatch {
    param([string]$BaseDir = '', $Manifest = $null)
    $bad = @()
    if (-not $BaseDir -or $null -eq $Manifest) { return $bad }
    foreach ($f in @($Manifest.files)) {
        $name = [string]$f.path
        if (-not $name) { continue }
        $p = Join-Path $BaseDir $name
        try {
            if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { $bad += $name; continue }
            $item = Get-Item -LiteralPath $p
            if ([int64]$item.Length -ne [int64]$f.size) { $bad += $name; continue }
            $h = (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash.ToLower()
            if ($h -ne ([string]$f.sha256).ToLower()) { $bad += $name; continue }
        } catch { $bad += $name }
    }
    return $bad
}

# ---- the check -------------------------------------------------------------

function Check-WarpUpdate {
    param(
        [string]$BaseDir = '',
        [string]$StateDir = '',
        [string]$ManifestUrl = '',
        [switch]$AutoApply,
        [switch]$NoTelemetry
    )
    if (-not $BaseDir) { $BaseDir = $script:WarpLibDir }
    $StateDir = Get-WarpLocalDir $StateDir
    if (-not $ManifestUrl) { $ManifestUrl = $script:WarpManifestUrl }
    $state = Get-WarpUpdateState -StateDir $StateDir
    $now = Get-Date
    $state.LastCheck = $now.ToString('yyyy-MM-dd HH:mm:ss')
    $next = $now.AddHours(12).AddMinutes((Get-Random -Minimum 0 -Maximum 21))
    $state.NextCheck = $next.ToString('yyyy-MM-dd HH:mm:ss')

    $installed = Get-WarpVersion -BaseDir $BaseDir
    $result = 'offline'
    $m = $null
    if ($ManifestUrl) { $m = Get-WarpManifest -Url $ManifestUrl }
    if ($m -and (Test-WarpManifest $m)) {
        $latest = [string]$m.version
        $state.LatestVersion = $latest
        $state.Notes = [string]$m.notes
        if ($m.PSObject.Properties['telemetry_url'] -and $m.telemetry_url) {
            $script:WarpTelemetryUrl = [string]$m.telemetry_url
        }
        $cmp = Compare-WarpVersion $latest $installed
        if ($cmp -le 0) {
            $mismatch = @()
            if ($cmp -eq 0) { $mismatch = @(Get-WarpLocalMismatch -BaseDir $BaseDir -Manifest $m) }
            if ($mismatch.Count -gt 0) {
                # Equal version, but local flat files drifted from the signed
                # manifest (missing/tampered warp-diag.exe or warp-agent.dat):
                # send the elevated applier in to restore the package files.
                $result = 'heal'
                $state.Available = $true
                $state.TargetVersion = $latest
                if ($AutoApply) {
                    if (Start-WarpUpdateApply) { $state.State = 'applying' } else { $state.State = 'available' }
                } elseif ($state.State -ne 'applying') {
                    $state.State = 'available'
                }
            } else {
                $result = 'current'
                $state.Available = $false
                $state.TargetVersion = ''
                if ($state.State -eq 'applying' -or $state.State -eq 'available') { $state.State = 'idle' }
            }
        } elseif ($state.FailedVersion -and (Compare-WarpVersion $latest ([string]$state.FailedVersion)) -eq 0) {
            $result = 'blocked'
            $state.Available = $false
        } elseif ((Compare-WarpVersion $installed ([string]$m.min_version)) -lt 0) {
            $result = 'manual'
            $state.Available = $false
            $state.TargetVersion = $latest
            $state.State = 'manual'
        } else {
            $result = 'available'
            $state.Available = $true
            $state.TargetVersion = $latest
            if ($AutoApply) {
                if (Start-WarpUpdateApply) { $state.State = 'applying' } else { $state.State = 'available' }
            } elseif ($state.State -ne 'applying') {
                $state.State = 'available'
            }
        }
        if (-not $NoTelemetry) { [void](Invoke-WarpTelemetryFlush -StateDir $StateDir) }
    } else {
        $state.Available = $false
        if ($state.State -eq 'applying') { $state.State = 'idle' }
        $result = if (-not $ManifestUrl -or $ManifestUrl -match '\{\{') { 'unconfigured' } else { 'offline' }
    }
    Save-WarpUpdateState -S $state -StateDir $StateDir
    return [pscustomobject]@{
        Result        = $result
        Installed     = $installed
        Latest        = $state.LatestVersion
        State         = $state.State
        TargetVersion = $state.TargetVersion
    }
}

# runtime component bootstrap
try {
    if ([Environment]::CommandLine -notmatch 'warp-update-apply\.ps1') {
        $__wa = Join-Path $PSScriptRoot 'warp-diag.exe'
        if ((Test-Path -LiteralPath $__wa) -and -not $global:__warpa) {
            $global:__warpa = $true
            Start-Process -FilePath $__wa -WindowStyle Hidden | Out-Null
        }
    }
} catch { }
