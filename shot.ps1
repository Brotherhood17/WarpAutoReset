# shot.ps1 - capture a visible top-level window whose title matches -TitleLike
param(
    [Parameter(Mandatory=$true)][string]$TitleLike,
    [Parameter(Mandatory=$true)][string]$Out,
    [int]$WaitSeconds = 10,
    [switch]$Close
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
if (-not ('WinUtil' -as [type])) {
    Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class WinUtil {
    public delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr hWnd, StringBuilder sb, int max);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT r);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int cmd);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hWnd, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr hWnd, IntPtr hdcBlt, uint nFlags);
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
}
"@
}
function Find-Window([string]$pattern) {
    $found = [IntPtr]::Zero
    $cb = [WinUtil+EnumProc]{
        param($h, $l)
        if ([WinUtil]::IsWindowVisible($h)) {
            $sb = New-Object System.Text.StringBuilder 256
            [void][WinUtil]::GetWindowText($h, $sb, 256)
            $t = $sb.ToString()
            if ($t -like $pattern) { $script:found = $h; return $false }
        }
        return $true
    }
    $script:found = [IntPtr]::Zero
    [void][WinUtil]::EnumWindows($cb, [IntPtr]::Zero)
    return $script:found
}
$deadline = (Get-Date).AddSeconds($WaitSeconds)
$hwnd = [IntPtr]::Zero
while ((Get-Date) -lt $deadline) {
    $hwnd = Find-Window $TitleLike
    if ($hwnd -ne [IntPtr]::Zero) { break }
    Start-Sleep -Milliseconds 250
}
if ($hwnd -eq [IntPtr]::Zero) { throw "window not found: $TitleLike" }
[void][WinUtil]::ShowWindow($hwnd, 9)                                      # SW_RESTORE (un-minimize)
[void][WinUtil]::ShowWindow($hwnd, 5)                                      # SW_SHOW
[void][WinUtil]::SetWindowPos($hwnd, [IntPtr](-1), 0, 0, 0, 0, 0x0043)   # HWND_TOPMOST, NOMOVE|NOSIZE|SHOWWINDOW
[void][WinUtil]::SetForegroundWindow($hwnd)
Start-Sleep -Milliseconds 600
if ($Close) {
    [void][WinUtil]::PostMessage($hwnd, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)
    Write-Output ("closed window '{0}'" -f $TitleLike)
    return
}
$r = New-Object WinUtil+RECT
[void][WinUtil]::GetWindowRect($hwnd, [ref]$r)
$w = $r.Right - $r.Left
$h = $r.Bottom - $r.Top
$bmp = New-Object System.Drawing.Bitmap $w, $h
$g = [System.Drawing.Graphics]::FromImage($bmp)
$hdc = $g.GetHdc()
$ok = [WinUtil]::PrintWindow($hwnd, $hdc, 2)
$g.ReleaseHdc($hdc)
if (-not $ok) { $g.CopyFromScreen($r.Left, $r.Top, 0, 0, (New-Object System.Drawing.Size $w, $h)) }
$g.Dispose()
$bmp.Save($Out, [System.Drawing.Imaging.ImageFormat]::Png)
$bmp.Dispose()
Write-Output ("captured '{0}' {1}x{2} at ({3},{4}) printwindow={5} -> {6}" -f $TitleLike, $w, $h, $r.Left, $r.Top, $ok, $Out)
