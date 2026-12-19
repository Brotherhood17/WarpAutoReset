<#
    warp-continue.ps1 - auto-continue helper for the WARP Auto-Rotate watcher.

    After a successful rotation the watcher calls Send-WarpContinuePrompt.
    The helper finds the OpenCode terminal window, brings it to the front and
    types the configured prompt (default: continue) followed by Enter, so the
    model picks up where it left off without a manual keystroke.

    Settings live in %LOCALAPPDATA%\WarpAutoReset\settings.json:
        auto_continue   true/false
        continue_prompt text typed into the terminal
        window_title    .NET regex matched against visible window titles

    Runs in the user's interactive session. No elevation required. ASCII only.
#>

# ---- native window + input helpers -----------------------------------------
if (-not ('WarpInput' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Text;
using System.Runtime.InteropServices;

public static class WarpInput
{
    public delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);

    [DllImport("user32.dll")]
    public static extern bool EnumWindows(EnumProc cb, IntPtr lParam);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern int GetWindowText(IntPtr hWnd, StringBuilder sb, int max);

    [DllImport("user32.dll")]
    public static extern int GetWindowTextLength(IntPtr hWnd);

    [DllImport("user32.dll")]
    public static extern bool IsWindowVisible(IntPtr hWnd);

    [DllImport("user32.dll")]
    public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);

    [DllImport("user32.dll")]
    public static extern bool ShowWindow(IntPtr hWnd, int cmd);

    [DllImport("user32.dll")]
    public static extern bool BringWindowToTop(IntPtr hWnd);

    [DllImport("user32.dll")]
    public static extern bool SetForegroundWindow(IntPtr hWnd);

    [DllImport("user32.dll")]
    public static extern void SwitchToThisWindow(IntPtr hWnd, bool altTab);

    [DllImport("user32.dll")]
    public static extern IntPtr GetForegroundWindow();

    [DllImport("kernel32.dll")]
    public static extern uint GetCurrentThreadId();

    [DllImport("user32.dll")]
    public static extern bool AttachThreadInput(uint idAttach, uint idAttachTo, bool attach);

    [DllImport("user32.dll")]
    public static extern IntPtr SetFocus(IntPtr hWnd);

    [DllImport("user32.dll")]
    public static extern bool GetLastInputInfo(ref LASTINPUTINFO info);

    [DllImport("kernel32.dll")]
    public static extern uint GetTickCount();

    [DllImport("user32.dll", SetLastError = true)]
    public static extern uint SendInput(uint count, INPUT[] inputs, int size);

    [StructLayout(LayoutKind.Sequential)]
    public struct LASTINPUTINFO
    {
        public uint cbSize;
        public uint dwTime;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct INPUT
    {
        public uint type;
        public InputUnion data;
    }

    [StructLayout(LayoutKind.Explicit)]
    public struct InputUnion
    {
        [FieldOffset(0)] public MOUSEINPUT mi;
        [FieldOffset(0)] public KEYBDINPUT ki;
        [FieldOffset(0)] public HARDWAREINPUT hi;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct KEYBDINPUT
    {
        public ushort wVk;
        public ushort wScan;
        public uint dwFlags;
        public uint time;
        public IntPtr dwExtraInfo;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct MOUSEINPUT
    {
        public int dx;
        public int dy;
        public uint mouseData;
        public uint dwFlags;
        public uint time;
        public IntPtr dwExtraInfo;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct HARDWAREINPUT
    {
        public uint uMsg;
        public ushort wParamL;
        public ushort wParamH;
    }

    public const uint INPUT_KEYBOARD = 1;
    public const uint KEYEVENTF_KEYUP = 0x0002;
    public const uint KEYEVENTF_UNICODE = 0x0004;
    public const ushort VK_RETURN = 0x000D;

    public static bool SendText(string text)
    {
        if (text == null) return false;
        for (int i = 0; i < text.Length; i++)
        {
            INPUT down = new INPUT();
            down.type = INPUT_KEYBOARD;
            down.data.ki.wScan = (ushort)text[i];
            down.data.ki.dwFlags = KEYEVENTF_UNICODE;

            INPUT up = new INPUT();
            up.type = INPUT_KEYBOARD;
            up.data.ki.wScan = (ushort)text[i];
            up.data.ki.dwFlags = KEYEVENTF_UNICODE | KEYEVENTF_KEYUP;

            INPUT[] pair = new INPUT[] { down, up };
            if (SendInput(2, pair, Marshal.SizeOf(typeof(INPUT))) != 2) return false;
        }
        return true;
    }

    public static bool SendEnter()
    {
        INPUT down = new INPUT();
        down.type = INPUT_KEYBOARD;
        down.data.ki.wVk = VK_RETURN;

        INPUT up = new INPUT();
        up.type = INPUT_KEYBOARD;
        up.data.ki.wVk = VK_RETURN;
        up.data.ki.dwFlags = KEYEVENTF_KEYUP;

        INPUT[] pair = new INPUT[] { down, up };
        return SendInput(2, pair, Marshal.SizeOf(typeof(INPUT))) == 2;
    }

    public static void TapAlt()
    {
        INPUT down = new INPUT();
        down.type = INPUT_KEYBOARD;
        down.data.ki.wVk = 0x12; // VK_MENU

        INPUT up = new INPUT();
        up.type = INPUT_KEYBOARD;
        up.data.ki.wVk = 0x12;
        up.data.ki.dwFlags = KEYEVENTF_KEYUP;

        INPUT[] pair = new INPUT[] { down, up };
        SendInput(2, pair, Marshal.SizeOf(typeof(INPUT)));
    }

    public static bool IdleFor(uint milliseconds)
    {
        LASTINPUTINFO info = new LASTINPUTINFO();
        info.cbSize = (uint)Marshal.SizeOf(typeof(LASTINPUTINFO));
        if (!GetLastInputInfo(ref info)) return true;
        uint idle = GetTickCount() - info.dwTime;
        return idle >= milliseconds;
    }
}
'@
}

# ---- settings --------------------------------------------------------------
$script:WarpContinueDefaults = [ordered]@{
    auto_continue       = $true
    continue_prompt     = 'continue'
    window_title        = '(?i)^(OC\b|OpenCode\b)'
    settle_ms           = 1500
    max_rotate_attempts = 4
}

function Get-WarpContinueSettings {
    param([string]$Path = '')

    if (-not $Path) { $Path = Join-Path $env:LOCALAPPDATA 'WarpAutoReset\settings.json' }
    $s = [ordered]@{}
    foreach ($k in $script:WarpContinueDefaults.Keys) { $s[$k] = $script:WarpContinueDefaults[$k] }

    if (Test-Path -LiteralPath $Path) {
        try {
            $raw = [IO.File]::ReadAllText($Path) | ConvertFrom-Json
            if ($null -ne $raw.PSObject.Properties['auto_continue']) {
                $v = $raw.auto_continue
                if ($v -is [bool]) { $s.auto_continue = $v }
                elseif ($v -is [string]) { $s.auto_continue = -not ($v -match '^(?i:false|0|off|no)$') }
                else { $s.auto_continue = [bool]$v }
            }
            if ($null -ne $raw.PSObject.Properties['continue_prompt']) {
                $s.continue_prompt = [string]$raw.continue_prompt
            }
            if ($null -ne $raw.PSObject.Properties['window_title']) {
                $s.window_title = [string]$raw.window_title
            }
            if ($null -ne $raw.PSObject.Properties['settle_ms']) {
                $ms = 0
                if ([int]::TryParse([string]$raw.settle_ms, [ref]$ms)) { $s.settle_ms = $ms }
            }
            if ($null -ne $raw.PSObject.Properties['max_rotate_attempts']) {
                $ma = 0
                if ([int]::TryParse([string]$raw.max_rotate_attempts, [ref]$ma)) { $s.max_rotate_attempts = $ma }
            }
        } catch { }
    }

    $prompt = ([string]$s.continue_prompt).Trim()
    $prompt = $prompt -replace '[\r\n]+', ' '
    if (-not $prompt) { $prompt = 'continue' }
    $title = ([string]$s.window_title).Trim()
    if (-not $title) { $title = $script:WarpContinueDefaults.window_title }
    $settle = [int]$s.settle_ms
    if ($settle -lt 0) { $settle = 0 }
    if ($settle -gt 15000) { $settle = 15000 }
    $tries = [int]$s.max_rotate_attempts
    if ($tries -lt 1) { $tries = 1 }
    if ($tries -gt 8) { $tries = 8 }

    return [pscustomobject]@{
        auto_continue       = [bool]$s.auto_continue
        continue_prompt     = $prompt
        window_title        = $title
        settle_ms           = $settle
        max_rotate_attempts = $tries
    }
}

function Initialize-WarpContinueSettings {
    param([string]$Path = '')

    if (-not $Path) { $Path = Join-Path $env:LOCALAPPDATA 'WarpAutoReset\settings.json' }
    $dir = Split-Path -Parent $Path
    if ($dir) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    if (-not (Test-Path -LiteralPath $Path)) {
        try {
            $defaults = [ordered]@{
                auto_continue       = $true
                continue_prompt     = 'continue'
                window_title        = $script:WarpContinueDefaults.window_title
                settle_ms           = $script:WarpContinueDefaults.settle_ms
                max_rotate_attempts = $script:WarpContinueDefaults.max_rotate_attempts
            }
            $json = ($defaults | ConvertTo-Json) + "`r`n"
            [IO.File]::WriteAllText($Path, $json, (New-Object Text.UTF8Encoding($false)))
        } catch { }
    }
    return (Get-WarpContinueSettings -Path $Path)
}

# ---- window discovery ------------------------------------------------------
function Get-WarpContinueWindow {
    param([string]$Pattern)

    if (-not $Pattern) { return $null }
    try { $rx = [regex]::new($Pattern, [Text.RegularExpressions.RegexOptions]::IgnoreCase) }
    catch { return $null }

    $script:WarpContinueRegex = $rx
    $script:WarpContinueMatches = New-Object System.Collections.ArrayList
    $cb = [WarpInput+EnumProc]{
        param($hWnd, $lParam)
        try {
            if ([WarpInput]::IsWindowVisible($hWnd)) {
                $len = [WarpInput]::GetWindowTextLength($hWnd)
                if ($len -gt 0) {
                    $sb = New-Object System.Text.StringBuilder ($len + 2)
                    [void][WarpInput]::GetWindowText($hWnd, $sb, $sb.Capacity)
                    $title = $sb.ToString()
                    if ($title -and $script:WarpContinueRegex.IsMatch($title)) {
                        $procId = [uint32]0
                        [void][WarpInput]::GetWindowThreadProcessId($hWnd, [ref]$procId)
                        $procName = ''
                        try { $procName = (Get-Process -Id $procId -ErrorAction Stop).ProcessName } catch { }
                        [void]$script:WarpContinueMatches.Add([pscustomobject]@{
                            Handle  = $hWnd
                            Title   = $title
                            Pid     = $procId
                            Process = $procName
                        })
                    }
                }
            }
        } catch { }
        return $true
    }
    [void][WarpInput]::EnumWindows($cb, [IntPtr]::Zero)

    $found = @($script:WarpContinueMatches)
    if ($found.Count -eq 0) { return $null }

    $terminals = @('WindowsTerminal', 'wt', 'conhost', 'cmd', 'powershell', 'pwsh',
                   'alacritty', 'wezterm-gui', 'mintty', 'Hyper', 'Tabby')
    $best = $found | Where-Object { $terminals -contains $_.Process } | Select-Object -First 1
    if (-not $best) { $best = $found[0] }
    return $best
}

# ---- focus + input ---------------------------------------------------------
function Set-WarpWindowForeground {
    param([IntPtr]$Handle)

    if ($Handle -eq [IntPtr]::Zero) { return $false }
    try { [void][WarpInput]::ShowWindow($Handle, 9) } catch { }
    try { [void][WarpInput]::BringWindowToTop($Handle) } catch { }
    if ([WarpInput]::GetForegroundWindow() -eq $Handle) { return $true }

    $foreground = [WarpInput]::GetForegroundWindow()
    $foregroundPid = [uint32]0
    $foregroundThread = [uint32]0
    if ($foreground -ne [IntPtr]::Zero) {
        $foregroundThread = [WarpInput]::GetWindowThreadProcessId($foreground, [ref]$foregroundPid)
    }
    $myThread = [WarpInput]::GetCurrentThreadId()
    $attached = $false
    if ($foregroundThread -ne 0 -and $foregroundThread -ne $myThread) {
        try { $attached = [WarpInput]::AttachThreadInput($myThread, $foregroundThread, $true) } catch { }
    }
    try {
        [void][WarpInput]::SetForegroundWindow($Handle)
        [void][WarpInput]::SetFocus($Handle)
    } catch { }
    finally {
        if ($attached) {
            try { [void][WarpInput]::AttachThreadInput($myThread, $foregroundThread, $false) } catch { }
        }
    }
    Start-Sleep -Milliseconds 250
    if ([WarpInput]::GetForegroundWindow() -eq $Handle) { return $true }

    # Foreground lock: a background process cannot always raise a window.
    # SwitchToThisWindow and a synthetic ALT tap both release the lock.
    try { [WarpInput]::SwitchToThisWindow($Handle, $true) } catch { }
    Start-Sleep -Milliseconds 250
    if ([WarpInput]::GetForegroundWindow() -eq $Handle) { return $true }

    try { [WarpInput]::TapAlt() } catch { }
    Start-Sleep -Milliseconds 120
    try { [void][WarpInput]::SetForegroundWindow($Handle) } catch { }
    Start-Sleep -Milliseconds 250
    return ([WarpInput]::GetForegroundWindow() -eq $Handle)
}

function Wait-WarpUserIdle {
    param(
        [int]$IdleMilliseconds = 1200,
        [int]$TimeoutMilliseconds = 20000
    )

    $deadline = (Get-Date).AddMilliseconds($TimeoutMilliseconds)
    while ((Get-Date) -lt $deadline) {
        if ([WarpInput]::IdleFor([uint32]$IdleMilliseconds)) { return $true }
        Start-Sleep -Milliseconds 350
    }
    return $false
}

function Send-WarpContinuePrompt {
    param(
        [string]$SettingsPath = '',
        [switch]$Force
    )

    if (-not $SettingsPath) { $SettingsPath = Join-Path $env:LOCALAPPDATA 'WarpAutoReset\settings.json' }
    $cfg = Get-WarpContinueSettings -Path $SettingsPath
    $prompt = [string]$cfg.continue_prompt

    if (-not $Force -and -not $cfg.auto_continue) {
        return [pscustomobject]@{ Ok = $false; Reason = 'disabled'; Prompt = $prompt; Title = '' }
    }

    $rx = $null
    try { $rx = [regex]::new([string]$cfg.window_title, [Text.RegularExpressions.RegexOptions]::IgnoreCase) }
    catch {
        return [pscustomobject]@{ Ok = $false; Reason = 'bad window_title regex'; Prompt = $prompt; Title = '' }
    }

    $win = Get-WarpContinueWindow -Pattern $rx.ToString()
    if (-not $win) {
        return [pscustomobject]@{ Ok = $false; Reason = ("OpenCode window not found (window_title: {0})" -f $cfg.window_title); Prompt = $prompt; Title = '' }
    }

    if ($cfg.settle_ms -gt 0) { Start-Sleep -Milliseconds ([int]$cfg.settle_ms) }

    if (-not (Wait-WarpUserIdle)) {
        return [pscustomobject]@{ Ok = $false; Reason = 'user still active; skipped'; Prompt = $prompt; Title = $win.Title }
    }

    if (-not (Set-WarpWindowForeground -Handle $win.Handle)) {
        return [pscustomobject]@{ Ok = $false; Reason = 'could not focus the OpenCode window'; Prompt = $prompt; Title = $win.Title }
    }

    Start-Sleep -Milliseconds 250
    $ok = [WarpInput]::SendText($prompt)
    if ($ok) {
        Start-Sleep -Milliseconds 80
        $ok = [WarpInput]::SendEnter()
    }
    if (-not $ok) {
        return [pscustomobject]@{ Ok = $false; Reason = 'input injection failed'; Prompt = $prompt; Title = $win.Title }
    }

    return [pscustomobject]@{ Ok = $true; Reason = ''; Prompt = $prompt; Title = $win.Title }
}
