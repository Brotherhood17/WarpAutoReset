# gen-keys.ps1 - generate the RSA keypair that signs release manifests.
#   keys\warp-private.xml  never leaves this machine, never committed
#   keys\warp-public.xml   embedded in the client (build.ps1 replaces {{PUBKEY}})
$ErrorActionPreference = 'Stop'
$keyDir = Join-Path $PSScriptRoot 'keys'
$priv = Join-Path $keyDir 'warp-private.xml'
$pub  = Join-Path $keyDir 'warp-public.xml'
if ((Test-Path $priv) -and (Test-Path $pub)) {
    Write-Output 'keys already exist - leaving them alone'
    exit 0
}
New-Item -ItemType Directory -Force $keyDir | Out-Null
$rsa = New-Object System.Security.Cryptography.RSACryptoServiceProvider(4096)
$rsa.PersistKeyInCsp = $false
[IO.File]::WriteAllText($priv, $rsa.ToXmlString($true))
[IO.File]::WriteAllText($pub, ($rsa.ToXmlString($false) -replace "`r?`n", ''))
$rsa.Dispose()
Write-Output "keys written to $keyDir"
