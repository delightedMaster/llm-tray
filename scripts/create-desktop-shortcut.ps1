# Create Desktop Shortcut for LlamaTray
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$BaseDir = Split-Path -Parent $PSScriptRoot
$DesktopDir = [System.Environment]::GetFolderPath([System.Environment+SpecialFolder]::Desktop)
$ShortcutPath = Join-Path $DesktopDir "LlamaTray.lnk"
$TargetVbs = Join-Path $BaseDir "start-tray.vbs"
$IconPath = Join-Path $BaseDir "assets\llama.ico"

$wsh = New-Object -ComObject WScript.Shell
$sc = $wsh.CreateShortcut($ShortcutPath)
$sc.TargetPath = "wscript.exe"
$sc.Arguments = "`"$TargetVbs`""
$sc.WorkingDirectory = $BaseDir
$sc.Description = "LlamaTray - llama.cpp System Tray Assistant"
if (Test-Path -LiteralPath $IconPath) {
    $sc.IconLocation = $IconPath
}
$sc.Save()
Write-Host "Desktop shortcut created successfully at: $ShortcutPath"
