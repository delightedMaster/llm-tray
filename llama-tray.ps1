# Backward-compatibility shim forwarding to llm-tray.ps1
param(
    [switch]$SelfTest,
    [string]$StartProfile = ""
)
$target = Join-Path $PSScriptRoot "llm-tray.ps1"
& $target @PSBoundParameters
