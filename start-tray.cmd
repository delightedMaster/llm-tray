@echo off
rem LLM-Tray - Double-click Launcher
cd /d "%~dp0"
start "" wscript.exe "%~dp0start-tray.vbs"
exit /b
