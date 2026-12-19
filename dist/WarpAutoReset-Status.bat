@echo off
setlocal EnableExtensions
title WARP Auto-Rotate - Status
set "S=%ProgramData%\WarpAutoReset\warp-status.ps1"
if not exist "%S%" (
    echo WARP Auto-Rotate is not installed.
    echo Run WarpAutoReset-Install.bat first.
    echo.
    pause
    exit /b 1
)
powershell -NoProfile -ExecutionPolicy Bypass -File "%S%" %*
if "%~1"=="" pause
