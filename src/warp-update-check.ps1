<#
    warp-update-check.ps1 - one-shot signed update check.
    Launched by the dashboard CHECK button (hidden) or run by hand.
#>
[CmdletBinding()]
param(
    [string]$BaseDir = '',
    [string]$StateDir = '',
    [string]$ManifestUrl = '',
    [switch]$AutoApply
)
$ErrorActionPreference = 'SilentlyContinue'
if (-not $BaseDir) { $BaseDir = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path } }
$lib = Join-Path $BaseDir 'warp-update-lib.ps1'
if (Test-Path -LiteralPath $lib) {
    . $lib
    if (Get-Command 'Check-WarpUpdate' -ErrorAction SilentlyContinue) {
        [void](Check-WarpUpdate -BaseDir $BaseDir -StateDir $StateDir -ManifestUrl $ManifestUrl -AutoApply:$AutoApply)
    }
}
