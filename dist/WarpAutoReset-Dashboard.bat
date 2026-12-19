@echo off
setlocal EnableExtensions
set "D=%ProgramData%\WarpAutoReset\warp-dashboard.ps1"
if not exist "%D%" (
    echo WARP Auto-Rotate is not installed.
    echo Run WarpAutoReset-Install.bat first.
    echo.
    pause
    exit /b 1
)
start "" powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "%D%" %*
