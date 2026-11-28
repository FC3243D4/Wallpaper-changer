@echo off
rem Starts the graphical installer without a console window.
rem Use this instead of double-clicking the .ps1: that usually just opens an editor, and the default
rem execution policy blocks scripts. pwsh (PowerShell 7) is preferred; otherwise the wizard itself offers to install it.
where pwsh >nul 2>nul
if %errorlevel%==0 (
    start "" pwsh -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "%~dp0Install-Windows-GUI.ps1"
) else (
    start "" powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0Install-Windows-GUI.ps1"
)
