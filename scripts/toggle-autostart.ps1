# Toggle Windows Startup Autostart for LlamaTray
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$BaseDir = Split-Path -Parent $PSScriptRoot
$StartupDir = [System.Environment]::GetFolderPath([System.Environment+SpecialFolder]::Startup)
$ShortcutPath = Join-Path $StartupDir "LlamaTray.lnk"
$TargetVbs = Join-Path $BaseDir "start-tray.vbs"
$IconPath = Join-Path $BaseDir "assets\llama.ico"

if (Test-Path -LiteralPath $ShortcutPath) {
    Remove-Item -LiteralPath $ShortcutPath -Force
    Write-Host "Disabled Windows startup for LlamaTray."
} else {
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
    Write-Host "Enabled Windows startup for LlamaTray (placed in Startup folder)."
}
