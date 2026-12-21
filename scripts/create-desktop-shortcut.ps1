# Create Desktop Shortcut for LLM-Tray
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$BaseDir = Split-Path -Parent $PSScriptRoot
$DesktopDir = [System.Environment]::GetFolderPath([System.Environment+SpecialFolder]::Desktop)
$ShortcutPath = Join-Path $DesktopDir "LLM-Tray.lnk"
$TargetVbs = Join-Path $BaseDir "start-tray.vbs"
$IconPath = Join-Path $BaseDir "assets\llama.ico"

$wsh = New-Object -ComObject WScript.Shell
$sc = $wsh.CreateShortcut($ShortcutPath)
$sc.TargetPath = "wscript.exe"
$sc.Arguments = "`"$TargetVbs`""
$sc.WorkingDirectory = $BaseDir
$sc.Description = "LLM-Tray - Basalt & llama.cpp System Tray Manager"
if (Test-Path -LiteralPath $IconPath) {
    $sc.IconLocation = $IconPath
}
$sc.Save()
Write-Host "Desktop shortcut created successfully at: $ShortcutPath"
