@echo off
rem LlamaTray - Double-click Launcher
cd /d "%~dp0"
start "" wscript.exe "%~dp0start-tray.vbs"
exit /b
