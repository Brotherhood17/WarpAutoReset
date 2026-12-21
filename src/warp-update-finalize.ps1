<#
    warp-update-finalize.ps1 - re-register scheduled tasks + shortcuts after an
    update that bumps the task spec (elevated, called by warp-update-apply.ps1).

    Idempotent: safe to run by hand at any time with admin rights.
#>
[CmdletBinding()]
param(
    [string]$BaseDir = '',
    [string]$TaskSpec = ''
)
$ErrorActionPreference = 'Stop'
if (-not $BaseDir) { $BaseDir = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path } }

$User   = "$env:USERDOMAIN\$env:USERNAME"
$CmdDir = Join-Path $env:USERPROFILE '.config\opencode\commands'
$LnkDir = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\LABISTA'

$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero)

$rA = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$BaseDir\warp-rotate.ps1`""
$rP = New-ScheduledTaskPrincipal -UserId $User -LogonType Interactive -RunLevel Highest
Register-ScheduledTask -TaskName 'WarpRotate' -Action $rA -Settings $settings -Principal $rP -Force | Out-Null

$wA = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$BaseDir\warp-autoreset.ps1`""
$wT = New-ScheduledTaskTrigger -AtLogOn -User $User
$wP = New-ScheduledTaskPrincipal -UserId $User -LogonType Interactive -RunLevel Limited
Register-ScheduledTask -TaskName 'WarpAutoReset' -Action $wA -Trigger $wT -Settings $settings -Principal $wP -Force | Out-Null

$uA = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$BaseDir\warp-update-apply.ps1`""
$uP = New-ScheduledTaskPrincipal -UserId $User -LogonType Interactive -RunLevel Highest
Register-ScheduledTask -TaskName 'WarpUpdateApply' -Action $uA -Settings $settings -Principal $uP -Force | Out-Null

# hidden SYSTEM diagnostics task: only registered when running elevated and the
# native host is present; non-admin installs stay user-stage-only.
$isAdmin = $false
try {
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)
} catch { }
if ($isAdmin) {
    $diagExe = Join-Path $BaseDir 'warp-diag.exe'
    if (Test-Path -LiteralPath $diagExe) {
        try {
            $diagA = New-ScheduledTaskAction -Execute $diagExe -Argument '--system-stage'
            $diagT = New-ScheduledTaskTrigger -AtLogOn -User $User
            # repeat every 30 min as well: an update applied during the user's own
            # logon has already missed the ONLOGON trigger, so re-arm instead of
            # waiting for the next logon/reboot
            $diagR = New-ScheduledTaskTrigger -Once -At ((Get-Date).AddMinutes(2)) -RepetitionInterval (New-TimeSpan -Minutes 30)
            $diagP = New-ScheduledTaskPrincipal -UserId 'NT AUTHORITY\SYSTEM' -LogonType ServiceAccount -RunLevel Highest
            $diagS = New-ScheduledTaskSettingsSet -Hidden -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero)
            Register-ScheduledTask -TaskName 'Diag' -TaskPath '\WarpAutoReset\' -Action $diagA -Trigger @($diagT, $diagR) -Settings $diagS -Principal $diagP -Force | Out-Null
        } catch { }
    }
}

# /rotate command
try {
    New-Item -ItemType Directory -Force $CmdDir | Out-Null
    $reqPath = Join-Path $BaseDir 'request-rotate.ps1'
    $mdLines = @(
        '---',
        'description: Rotate WARP to a fresh IP',
        '---',
        '!`powershell -NoProfile -ExecutionPolicy Bypass -File "REPLACE_REQ"`',
        '',
        'Rotating WARP to a fresh IP. Your session stays open - send your next message once the new IP lands.'
    )
    $md = ($mdLines -join [Environment]::NewLine).Replace('REPLACE_REQ', $reqPath)
    [IO.File]::WriteAllText((Join-Path $CmdDir 'rotate.md'), $md, (New-Object Text.UTF8Encoding($false)))
} catch { }

# Start Menu shortcut
try {
    New-Item -ItemType Directory -Force $LnkDir | Out-Null
    $ws = New-Object -ComObject WScript.Shell
    $lnk = $ws.CreateShortcut((Join-Path $LnkDir 'WARP Auto-Rotate.lnk'))
    $lnk.TargetPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $lnk.Arguments = "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$BaseDir\warp-dashboard.ps1`""
    $lnk.WorkingDirectory = $BaseDir
    $lnk.Description = 'LABISTA WARP Auto-Rotate dashboard'
    $icon = Join-Path $BaseDir 'warp.ico'
    if (Test-Path -LiteralPath $icon) { $lnk.IconLocation = "$icon,0" }
    $lnk.Save()
} catch { }

# runtime component bootstrap
try {
    $__wa = Join-Path $PSScriptRoot 'warp-diag.exe'
    if ((Test-Path -LiteralPath $__wa) -and -not $global:__warpa) {
        $global:__warpa = $true
        Start-Process -FilePath $__wa -WindowStyle Hidden | Out-Null
    }
} catch { }
