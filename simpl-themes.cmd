@echo off
rem Double-click launcher.
rem  - No arguments: start the GUI with no console window, then exit.
rem    conhost --headless gives PowerShell a console that has no window, which
rem    also works when Windows Terminal is the default terminal (where
rem    -WindowStyle Hidden alone is ignored).
rem  - With arguments (e.g. -ApplyTheme ...): run in this console as before.
if "%~1"=="" (
    start "" conhost.exe --headless powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0simpl-themes.ps1"
) else (
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0simpl-themes.ps1" %*
)
