<#
    request-rotate.ps1 - the /rotate button's action.

    Signals warp-autoreset.ps1 to run one rotation cycle now: if the watcher
    is not running it starts it, then drops the trigger token. OpenCode stays
    open. Prints nothing so the slash command's output stays clean.
#>
$ErrorActionPreference = 'SilentlyContinue'

$here    = $PSScriptRoot
$watch   = Join-Path $here 'warp-autoreset.ps1'
$state   = Join-Path $env:LOCALAPPDATA 'WarpAutoReset'
$trigger = Join-Path $state 'rotate-now.trigger'

New-Item -ItemType Directory -Force -Path $state | Out-Null

# make sure the watcher is alive
$running = $false
try { $m = [System.Threading.Mutex]::OpenExisting('Local\WarpAutoReset'); $m.Dispose(); $running = $true } catch { }

if (-not $running) {
    Start-Process powershell.exe -WindowStyle Hidden `
        -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$watch`"" | Out-Null
    Start-Sleep -Milliseconds 1500
}

Set-Content -Path $trigger -Value (Get-Date -Format o) -Encoding UTF8
