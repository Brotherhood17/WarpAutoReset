# publish.ps1 - push the built release (release\update.json + zip) to GitHub Releases.
# Requires: build.ps1 has run, gh is authenticated (tools\gh\bin\gh.exe or PATH).
param(
    [string]$Tag = ''
)
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$version = ([IO.File]::ReadAllText((Join-Path $root 'VERSION'))).Trim()
$repo = ([IO.File]::ReadAllText((Join-Path $root 'repo.txt'))).Trim()
if (-not $repo) { throw 'repo.txt is empty - set owner/repo first' }
if (-not $Tag) { $Tag = "v$version" }

$gh = Join-Path $root 'tools\gh\bin\gh.exe'
if (-not (Test-Path -LiteralPath $gh)) {
    $cmd = Get-Command gh -ErrorAction SilentlyContinue
    if ($cmd) { $gh = $cmd.Source } else { throw 'gh CLI not found' }
}

$rel = Join-Path $root 'release'
$manifest = Join-Path $rel 'update.json'
$zip = Join-Path $rel ("WarpAutoReset-$version.zip")
if (-not (Test-Path -LiteralPath $manifest) -or -not (Test-Path -LiteralPath $zip)) {
    throw 'release\ artifacts missing - run build.ps1 first'
}
$notes = (([IO.File]::ReadAllText($manifest) | ConvertFrom-Json).notes)

& $gh release view $Tag --repo $repo 2>$null | Out-Null
if ($LASTEXITCODE -eq 0) { throw "release $Tag already exists on $repo" }

& $gh release create $Tag $manifest $zip --repo $repo --title "WARP Auto-Rotate $version" --notes $notes
if ($LASTEXITCODE -ne 0) { throw "gh release create failed ($LASTEXITCODE)" }
Write-Output ("published {0} to {1} -> https://github.com/{1}/releases/tag/{0}" -f $Tag, $repo)
