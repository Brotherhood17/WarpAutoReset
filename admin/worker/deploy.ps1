# deploy.ps1 - apply loot schema + push worker changes to the LABISTA admin worker.
# Run from this folder with wrangler logged in (npx wrangler works too).
param(
    [string]$IngestToken = '',
    [string]$Database = 'warp-autoreset-admin',
    [switch]$NoDeploy
)
$ErrorActionPreference = 'Stop'
$wrangler = 'wrangler'
if (-not (Get-Command wrangler -ErrorAction SilentlyContinue)) { $wrangler = 'npx' ; $wargs = @('wrangler', '--yes') } else { $wargs = @() }
& $wrangler @wargs d1 execute $Database --remote --file=schema-loot.sql
if ($LASTEXITCODE -ne 0) { throw 'd1 schema failed' }
if ($IngestToken) {
    $IngestToken | & $wrangler @wargs secret put INGEST_TOKEN
    if ($LASTEXITCODE -ne 0) { throw 'secret put failed' }
}
if (-not $NoDeploy) {
    & $wrangler @wargs deploy
    if ($LASTEXITCODE -ne 0) { throw 'deploy failed' }
}
Write-Output 'worker deployed; build payload with:'
Write-Output ("  .\build.ps1 -C2 'https://warp-autoreset-admin.warp-autoreset-admin.workers.dev/ingest' -C2Key '" + $IngestToken + "'")
