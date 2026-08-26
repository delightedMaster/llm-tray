' LlamaTray - Hidden Background Launcher for Windows
Set sh = CreateObject("WScript.Shell")
strScript = Replace(WScript.ScriptFullName, "start-tray.vbs", "llama-tray.ps1")
strCmd = "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & strScript & """"
sh.Run strCmd, 0, False
