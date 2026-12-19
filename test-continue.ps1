# test-continue.ps1 - real-window test for the auto-continue helper.
# Starts a WinForms window titled "WARP Continue Test", asks warp-continue.ps1
# to focus it and type the prompt, then checks what the textbox received.
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
. (Join-Path $root 'src\warp-continue.ps1')

$script:fails = 0
function Check([string]$Name, [bool]$Ok, [string]$Detail = '') {
    if ($Ok) { Write-Output ("PASS  {0}" -f $Name) }
    else { Write-Output ("FAIL  {0}  {1}" -f $Name, $Detail); $script:fails++ }
}

# ---- settings logic (no window needed) -------------------------------------
$cfgDir = Join-Path $env:TEMP ('warp-continue-cfg-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $cfgDir | Out-Null

$d = Get-WarpContinueSettings -Path (Join-Path $cfgDir 'missing.json')
Check 'defaults: auto_continue on' ($d.auto_continue -eq $true)
Check 'defaults: prompt is continue' ($d.continue_prompt -eq 'continue')
Check 'defaults: title regex matches OC | Greeting' ([regex]::IsMatch('OC | Greeting', $d.window_title, 'IgnoreCase'))
Check 'defaults: title regex rejects explorer' (-not [regex]::IsMatch('Downloads', $d.window_title, 'IgnoreCase'))
Check 'defaults: settle_ms 1500' ($d.settle_ms -eq 1500)

$off = Join-Path $cfgDir 'off.json'
[IO.File]::WriteAllText($off, '{"auto_continue":false}', (New-Object Text.UTF8Encoding($false)))
$r = Send-WarpContinuePrompt -SettingsPath $off
Check 'auto_continue false -> disabled' (($r.Ok -eq $false) -and ($r.Reason -eq 'disabled'))

$bad = Join-Path $cfgDir 'bad.json'
[IO.File]::WriteAllText($bad, '{"window_title":"([unclosed"}', (New-Object Text.UTF8Encoding($false)))
$r = Send-WarpContinuePrompt -SettingsPath $bad -Force
Check 'bad regex -> bad window_title regex' (($r.Ok -eq $false) -and ($r.Reason -eq 'bad window_title regex'))

$multi = Join-Path $cfgDir 'multi.json'
[IO.File]::WriteAllText($multi, "{`"continue_prompt`":`"keep going`r`nplease`",`"window_title`":`"^No Such Window 42$`"}", (New-Object Text.UTF8Encoding($false)))
$r = Send-WarpContinuePrompt -SettingsPath $multi -Force
Check 'multiline prompt collapses to one line' ($r.Prompt -eq 'keep going please')
Check 'missing window -> not found' (($r.Ok -eq $false) -and ($r.Reason -like 'OpenCode window not found*'))

$initPath = Join-Path $cfgDir 'init.json'
$i = Initialize-WarpContinueSettings -Path $initPath
Check 'initialize writes settings.json' (Test-Path -LiteralPath $initPath)
Check 'initialize returns defaults' ($i.auto_continue -and $i.continue_prompt -eq 'continue')
Remove-Item -LiteralPath $cfgDir -Recurse -Force -ErrorAction SilentlyContinue

$tmp = Join-Path $env:TEMP ('warp-continue-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $tmp | Out-Null
$settings = Join-Path $tmp 'settings.json'
$outFile  = Join-Path $tmp 'typed.txt'
$windowScript = Join-Path $tmp 'window.ps1'

$defaults = [ordered]@{
    auto_continue   = $true
    continue_prompt = 'continue'
    window_title    = '^WARP Continue Test$'
    settle_ms       = 0
}
[IO.File]::WriteAllText($settings, (($defaults | ConvertTo-Json) + "`r`n"), (New-Object Text.UTF8Encoding($false)))

$windowCode = @'
param([string]$OutFile)
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
$form = New-Object System.Windows.Forms.Form
$form.Text = 'WARP Continue Test'
$form.Width = 520
$form.Height = 180
$form.StartPosition = 'CenterScreen'
$form.TopMost = $true
$tb = New-Object System.Windows.Forms.TextBox
$tb.Multiline = $true
$tb.AcceptsReturn = $true
$tb.Dock = 'Fill'
$tb.Font = New-Object System.Drawing.Font('Consolas', 12)
$form.Controls.Add($tb)
$form.Add_Shown({
    $form.Activate()
    [void]$tb.Focus()
})
$tb.Add_TextChanged({
    try { [IO.File]::WriteAllText($OutFile, $tb.Text) } catch { }
})
[void]$form.ShowDialog()
'@
[IO.File]::WriteAllText($windowScript, $windowCode, (New-Object Text.UTF8Encoding($false)))

$errFile = Join-Path $tmp 'window-err.txt'
$logFile = Join-Path $tmp 'window-log.txt'
$child = Start-Process powershell.exe -PassThru -RedirectStandardError $errFile -RedirectStandardOutput $logFile -ArgumentList @(
    '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$windowScript`"", "`"$outFile`""
)

try {
    $deadline = (Get-Date).AddSeconds(12)
    $win = $null
    while ((Get-Date) -lt $deadline) {
        $win = Get-WarpContinueWindow -Pattern '^WARP Continue Test$'
        if ($win) { break }
        Start-Sleep -Milliseconds 300
    }
    if (-not $win) {
        $err = if (Test-Path -LiteralPath $errFile) { [IO.File]::ReadAllText($errFile) } else { '' }
        throw ("test window did not appear. child stderr: " + $err)
    }

    $result = Send-WarpContinuePrompt -SettingsPath $settings -Force
    if (-not $result.Ok) { throw ("send failed: " + $result.Reason) }

    $typed = ''
    $deadline = (Get-Date).AddSeconds(5)
    while ((Get-Date) -lt $deadline) {
        if (Test-Path -LiteralPath $outFile) {
            $typed = [IO.File]::ReadAllText($outFile)
            if ($typed -match 'continue') { break }
        }
        Start-Sleep -Milliseconds 150
    }
    if ($typed -notmatch 'continue') { throw ("window did not receive the prompt; got: " + $typed) }

    Write-Output ("PASS  focused '{0}' and typed '{1}'" -f $result.Title, $result.Prompt)
} finally {
    if ($child -and -not $child.HasExited) {
        Stop-Process -Id $child.Id -Force -ErrorAction SilentlyContinue
    }
    Start-Sleep -Milliseconds 200
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

if ($script:fails -gt 0) {
    Write-Output ("FAILED  {0} check(s)" -f $script:fails)
    exit 1
}
Write-Output 'all auto-continue checks passed'
