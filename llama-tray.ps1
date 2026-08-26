# LlamaTray - Lightweight Windows System Tray Manager for llama.cpp / llama-server
# Zero-dependency: Built with native PowerShell 5.1+ & .NET Windows Forms
param(
    [switch]$SelfTest,
    [switch]$Calibrate,
    [string]$StartProfile = ""
)

$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$script:BaseDir = $PSScriptRoot
$script:ConfigPath = Join-Path $script:BaseDir "config.json"
$script:CalibrationPath = Join-Path $script:BaseDir "calibration.json"
$script:ServerLog = Join-Path $script:BaseDir "server.log"
$script:TrayLog = Join-Path $script:BaseDir "tray.log"
$script:DefaultIconPath = Join-Path $script:BaseDir "assets\llama.ico"
$script:ServerProc = $null
$script:AttachedPid = $null
$script:State = "stopped"
$script:ActiveProfile = $null
$script:EffectiveGpuLayers = $null
$script:EffectiveContext = $null
$script:NotifyIcon = $null
$script:Mutex = $null
$script:AppContext = $null
$script:ProfileMenuItems = @{}
$script:AutostartMenuItem = $null

function Rotate-Log([string]$Path, [int]$MaximumSizeMB = 10, [int]$RetainedFiles = 3) {
    if (-not (Test-Path -LiteralPath $Path)) { return }
    $item = Get-Item -LiteralPath $Path -ErrorAction SilentlyContinue
    if (-not $item -or $item.Length -lt ($MaximumSizeMB * 1MB)) { return }
    for ($i = $RetainedFiles; $i -ge 1; $i--) {
        $source = if ($i -eq 1) { $Path } else { "$Path.$($i - 1)" }
        $destination = "$Path.$i"
        if (Test-Path -LiteralPath $destination) { Remove-Item -LiteralPath $destination -Force -ErrorAction SilentlyContinue }
        if (Test-Path -LiteralPath $source) { Move-Item -LiteralPath $source -Destination $destination -Force -ErrorAction SilentlyContinue }
    }
}

if (-not (Test-Path -LiteralPath $script:ConfigPath -PathType Leaf)) {
    $exampleConfig = Join-Path $script:BaseDir "config.example.json"
    if (Test-Path -LiteralPath $exampleConfig -PathType Leaf) {
        Copy-Item -LiteralPath $exampleConfig -Destination $script:ConfigPath -Force
    } else {
        throw "Configuration file not found: $script:ConfigPath"
    }
}

$script:Cfg = Get-Content -LiteralPath $script:ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
$logMaxSize = if ($script:Cfg.logging -and $script:Cfg.logging.maximumSizeMB) { [int]$script:Cfg.logging.maximumSizeMB } else { 10 }
$logRetained = if ($script:Cfg.logging -and $script:Cfg.logging.retainedFiles) { [int]$script:Cfg.logging.retainedFiles } else { 3 }

Rotate-Log $script:TrayLog $logMaxSize $logRetained
Rotate-Log $script:ServerLog $logMaxSize $logRetained

function Write-Log([string]$Message) {
    try {
        Rotate-Log $script:TrayLog $logMaxSize $logRetained
        $stamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
        Add-Content -LiteralPath $script:TrayLog -Value "[$stamp] $Message" -Encoding UTF8
    } catch { }
}

function Resolve-AppPath([string]$Path) {
    if (-not $Path) { return "" }
    if ([System.IO.Path]::IsPathRooted($Path)) { return [System.IO.Path]::GetFullPath($Path) }
    return [System.IO.Path]::GetFullPath((Join-Path $script:BaseDir $Path))
}

function Find-ServerExe {
    if ($script:Cfg.serverExe) {
        $resolved = Resolve-AppPath ([string]$script:Cfg.serverExe)
        if (Test-Path -LiteralPath $resolved -PathType Leaf) { return $resolved }
    }
    $candidates = @(
        (Join-Path $script:BaseDir "llama-server.exe"),
        (Join-Path $script:BaseDir "bin\llama-server.exe"),
        (Join-Path $script:BaseDir "..\llama-server.exe"),
        (Join-Path $script:BaseDir "..\..\llama-server.exe")
    )
    foreach ($c in $candidates) {
        if (Test-Path -LiteralPath $c -PathType Leaf) { return [System.IO.Path]::GetFullPath($c) }
    }
    $pathCmd = Get-Command "llama-server.exe" -ErrorAction SilentlyContinue
    if ($pathCmd) { return $pathCmd.Source }
    return ""
}

function Get-TrayIcon {
    $customIcon = if ($script:Cfg.iconPath) { Resolve-AppPath ([string]$script:Cfg.iconPath) } else { "" }
    if ($customIcon -and (Test-Path -LiteralPath $customIcon -PathType Leaf)) {
        try { return New-Object System.Drawing.Icon($customIcon) } catch { }
    }
    if (Test-Path -LiteralPath $script:DefaultIconPath -PathType Leaf) {
        try { return New-Object System.Drawing.Icon($script:DefaultIconPath) } catch { }
    }
    try {
        return [System.Drawing.SystemIcons]::Application
    } catch { return $null }
}

function Show-Notice([string]$Message, [string]$Title = "LlamaTray", [System.Windows.Forms.ToolTipIcon]$Icon = [System.Windows.Forms.ToolTipIcon]::Info) {
    Write-Log $Message
    if ($script:NotifyIcon) {
        try { $script:NotifyIcon.ShowBalloonTip(5000, $Title, $Message, $Icon) } catch { }
    } elseif (-not $SelfTest -and -not $Calibrate) {
        [void][System.Windows.Forms.MessageBox]::Show($Message, $Title)
    }
}

function Get-Profile([string]$ProfileKey) {
    if ($script:Cfg.profiles.$ProfileKey) { return $script:Cfg.profiles.$ProfileKey }
    throw "Unknown profile: $ProfileKey"
}

function Get-ProfileName([string]$ProfileKey) {
    if (-not $ProfileKey) { return "Stopped" }
    $p = Get-Profile $ProfileKey
    if ($p.displayName) { return [string]$p.displayName }
    return $ProfileKey
}

function Get-ModelPath([string]$ProfileKey) {
    $profile = Get-Profile $ProfileKey
    $rawPath = if ($profile.model) { [string]$profile.model } else { [string]$script:Cfg.model }
    return Resolve-AppPath $rawPath
}

function Get-MmprojPath([string]$ProfileKey) {
    $profile = Get-Profile $ProfileKey
    $rawPath = if ($profile.mmproj) { [string]$profile.mmproj } else { [string]$script:Cfg.mmproj }
    if (-not $rawPath) { return "" }
    return Resolve-AppPath $rawPath
}

function Get-CacheTypeK([string]$ProfileKey) {
    $profile = Get-Profile $ProfileKey
    if ($profile.cacheTypeK) { return [string]$profile.cacheTypeK }
    if ($script:Cfg.common -and $script:Cfg.common.cacheTypeK) { return [string]$script:Cfg.common.cacheTypeK }
    return "q8_0"
}

function Get-CacheTypeV([string]$ProfileKey) {
    $profile = Get-Profile $ProfileKey
    if ($profile.cacheTypeV) { return [string]$profile.cacheTypeV }
    if ($script:Cfg.common -and $script:Cfg.common.cacheTypeV) { return [string]$script:Cfg.common.cacheTypeV }
    return "q8_0"
}

function Get-LoadMode([string]$ProfileKey) {
    $profile = Get-Profile $ProfileKey
    if ($profile.loadMode) { return [string]$profile.loadMode }
    if ($script:Cfg.common -and $script:Cfg.common.loadMode) { return [string]$script:Cfg.common.loadMode }
    return "mlock"
}

function Get-FlashAttention([string]$ProfileKey) {
    $profile = Get-Profile $ProfileKey
    if ($profile.flashAttention) { return [string]$profile.flashAttention }
    if ($script:Cfg.common -and $script:Cfg.common.flashAttention) { return [string]$script:Cfg.common.flashAttention }
    return "on"
}

function Test-ServerLogPolicy {
    if (-not (Test-Path -LiteralPath $script:ServerLog -PathType Leaf)) { return $true }
    try {
        $tail = (Get-Content -LiteralPath $script:ServerLog -Tail 180 -Encoding UTF8 -ErrorAction Stop) -join "`n"
        if ($tail -match '(?i)(failed\s+to\s+.*mlock|mlock.*(failed|error)|cannot\s+.*mlock|failed\s+to\s+.*mmap|rpc.*(failed|error))') {
            Write-Log "load policy check failed: mlock or RPC error detected in server log"
            return $false
        }
    } catch { }
    return $true
}

function Test-RequiredFiles([string]$ProfileKey) {
    $serverExe = Find-ServerExe
    if (-not $serverExe) { throw "llama-server executable not found. Please specify 'serverExe' in config.json" }
    $modelPath = Get-ModelPath $ProfileKey
    if (-not (Test-Path -LiteralPath $modelPath -PathType Leaf)) { throw "Model file not found: $modelPath" }
    $mmproj = Get-MmprojPath $ProfileKey
    if ($mmproj -and -not (Test-Path -LiteralPath $mmproj -PathType Leaf)) {
        throw "Vision projector file not found: $mmproj"
    }
}

function Get-LocalHost {
    if (-not $script:Cfg.host -or $script:Cfg.host -eq "0.0.0.0") { return "127.0.0.1" }
    return [string]$script:Cfg.host
}

function Get-Port {
    if ($script:Cfg.port) { return [int]$script:Cfg.port }
    return 8080
}

function Test-Health {
    try {
        $uri = "http://$(Get-LocalHost):$(Get-Port)/health"
        $response = Invoke-WebRequest -UseBasicParsing -Uri $uri -TimeoutSec 3
        return $response.StatusCode -eq 200
    } catch { return $false }
}

function Test-Inference([string]$Alias) {
    try {
        $body = @{
            model = $Alias
            messages = @(@{ role = "user"; content = "Hello" })
            max_tokens = 8
            temperature = 0
        } | ConvertTo-Json -Depth 5
        $uri = "http://$(Get-LocalHost):$(Get-Port)/v1/chat/completions"
        $response = Invoke-RestMethod -Uri $uri -Method Post -ContentType "application/json" -Body $body -TimeoutSec 45
        return $null -ne $response.choices[0].message.content
    } catch {
        Write-Log ("Inference test error: " + $_.Exception.Message)
        return $false
    }
}

function Get-ExactServerProcesses {
    $serverExe = Find-ServerExe
    if (-not $serverExe) { return @() }
    $expected = [IO.Path]::GetFullPath($serverExe)
    return @(Get-Process -Name "llama-server" -ErrorAction SilentlyContinue | Where-Object {
        try { [IO.Path]::GetFullPath($_.Path) -eq $expected } catch { $false }
    })
}

function Get-PortOwner {
    try {
        return Get-NetTCPConnection -State Listen -LocalPort (Get-Port) -ErrorAction Stop | Select-Object -First 1
    } catch { return $null }
}

function Get-ServerCommandLine([int]$ProcessId) {
    try {
        return [string](Get-CimInstance Win32_Process -Filter "ProcessId=$ProcessId" -ErrorAction Stop).CommandLine
    } catch { return "" }
}

function Wait-PortReleased([int]$TimeoutSeconds = 6) {
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        $owner = Get-PortOwner
        if (-not $owner) { return $true }
        Start-Sleep -Milliseconds 300
    }
    return ($null -eq (Get-PortOwner))
}

function Stop-ExactProcess([int]$ProcessId) {
    if ($ProcessId -le 0) { return }
    $exact = @(Get-ExactServerProcesses | Where-Object { $_.Id -eq $ProcessId })
    if ($exact.Count -eq 0) {
        $proc = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
        if ($proc -and $proc.ProcessName -eq "llama-server") {
            Stop-Process -Id $ProcessId -Force -ErrorAction SilentlyContinue
            try { Wait-Process -Id $ProcessId -Timeout 10 -ErrorAction SilentlyContinue } catch { }
        } else {
            Write-Log "Refused to stop non-matching PID $ProcessId"
            return
        }
    } else {
        Stop-Process -Id $ProcessId -Force -ErrorAction SilentlyContinue
        try { Wait-Process -Id $ProcessId -Timeout 10 -ErrorAction SilentlyContinue } catch { }
    }
}

function Stop-Server {
    Write-Log "Stopping llama-server..."
    if ($script:ServerProc) {
        try { if (-not $script:ServerProc.HasExited) { Stop-ExactProcess $script:ServerProc.Id } } catch { }
        try { $script:ServerProc.Dispose() } catch { }
    }
    if ($script:AttachedPid) { Stop-ExactProcess ([int]$script:AttachedPid) }
    $script:ServerProc = $null
    $script:AttachedPid = $null
    $script:State = "stopped"
    $script:ActiveProfile = $null
    $script:EffectiveGpuLayers = $null
    $script:EffectiveContext = $null
    Update-Ui
    [void](Wait-PortReleased 6)
}

function Quote-Argument([string]$Value) {
    if ($Value -notmatch '[\s"]') { return $Value }
    return '"' + ($Value -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"'
}

function Build-Arguments([string]$ProfileKey, [int]$GpuLayers, [int]$ContextSize) {
    $profile = Get-Profile $ProfileKey
    $cpuMoeLayers = if ($null -ne $profile.cpuMoeLayers) { [int]$profile.cpuMoeLayers } elseif ($script:Cfg.common -and $null -ne $script:Cfg.common.cpuMoeLayers) { [int]$script:Cfg.common.cpuMoeLayers } else { 0 }
    $outputTokens = if ($profile.outputTokens) { [string]$profile.outputTokens } elseif ($script:Cfg.common -and $script:Cfg.common.outputTokens) { [string]$script:Cfg.common.outputTokens } else { "4096" }
    $parallel = if ($profile.parallel) { [string]$profile.parallel } elseif ($script:Cfg.common -and $script:Cfg.common.parallel) { [string]$script:Cfg.common.parallel } else { "1" }
    $alias = if ($profile.alias) { [string]$profile.alias } else { $ProfileKey }
    $host = if ($script:Cfg.host) { [string]$script:Cfg.host } else { "0.0.0.0" }
    $port = [string](Get-Port)

    $arguments = @(
        "-m", (Get-ModelPath $ProfileKey),
        "-ngl", [string]$GpuLayers,
        "-c", [string]$ContextSize,
        "-n", $outputTokens,
        "--parallel", $parallel,
        "--load-mode", (Get-LoadMode $ProfileKey),
        "--flash-attn", (Get-FlashAttention $ProfileKey),
        "--cache-type-k", (Get-CacheTypeK $ProfileKey),
        "--cache-type-v", (Get-CacheTypeV $ProfileKey),
        "--alias", $alias,
        "--host", $host,
        "--port", $port,
        "--cors-origins", "*",
        "--log-file", [string]$script:ServerLog
    )

    if ($cpuMoeLayers -gt 0) { $arguments += @("--n-cpu-moe", [string]$cpuMoeLayers) }
    if ($profile.reasoning) { $arguments += @("--reasoning", [string]$profile.reasoning) }
    if ($null -ne $profile.batchSize) { $arguments += @("--batch-size", [string]$profile.batchSize) }
    if ($null -ne $profile.ubatchSize) { $arguments += @("--ubatch-size", [string]$profile.ubatchSize) }
    if ([bool]$profile.kvUnified) { $arguments += "--kv-unified" }
    if ($null -ne $profile.ctxCheckpoints) { $arguments += @("--ctx-checkpoints", [string]$profile.ctxCheckpoints) }
    if ($null -ne $profile.checkpointMinStep) { $arguments += @("--checkpoint-min-step", [string]$profile.checkpointMinStep) }
    if ($null -ne $profile.cacheRam) { $arguments += @("--cache-ram", [string]$profile.cacheRam) }
    if ([bool]$profile.cacheIdleSlots) { $arguments += "--cache-idle-slots" }
    if ([bool]$profile.metrics) { $arguments += "--metrics" }
    
    $mmproj = Get-MmprojPath $ProfileKey
    if ($mmproj) {
        $arguments += @("--mmproj", $mmproj)
        if ($profile.imageMinTokens) { $arguments += @("--image-min-tokens", [string]$profile.imageMinTokens) }
    } else {
        $arguments += "--no-mmproj"
    }

    if ($profile.extraArgs -and ($profile.extraArgs -is [System.Collections.IEnumerable])) {
        foreach ($arg in $profile.extraArgs) {
            $arguments += [string]$arg
        }
    }

    return $arguments
}

function Start-OneAttempt([string]$ProfileKey, [int]$GpuLayers, [int]$ContextSize) {
    Test-RequiredFiles $ProfileKey
    Rotate-Log $script:ServerLog $logMaxSize $logRetained
    $serverExe = Find-ServerExe
    $args = Build-Arguments $ProfileKey $GpuLayers $ContextSize
    $argString = (($args | ForEach-Object { Quote-Argument ([string]$_) }) -join " ")
    Write-Log "Launch attempt profile=$ProfileKey ngl=$GpuLayers ctx=$ContextSize"
    Write-Log "Command: $serverExe $argString"

    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $serverExe
    $startInfo.Arguments = $argString
    $startInfo.WorkingDirectory = Split-Path -Parent $serverExe
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $startInfo
    [void]$process.Start()
    $script:ServerProc = $process

    $timeout = if ($script:Cfg.common -and $script:Cfg.common.startupTimeoutSeconds) { [int]$script:Cfg.common.startupTimeoutSeconds } else { 120 }
    $deadline = (Get-Date).AddSeconds($timeout)
    while ((Get-Date) -lt $deadline) {
        try { if ($process.HasExited) { break } } catch { break }
        if (Test-Health) {
            if (-not (Test-ServerLogPolicy)) {
                Show-Notice "Server failed mlock safety check. Terminating process to prevent disk swap." "Startup Failed" ([System.Windows.Forms.ToolTipIcon]::Error)
                try { if (-not $process.HasExited) { Stop-ExactProcess $process.Id } } catch { }
                try { $process.Dispose() } catch { }
                $script:ServerProc = $null
                return $false
            }
            $script:State = "running"
            $script:ActiveProfile = $ProfileKey
            $script:EffectiveGpuLayers = $GpuLayers
            $script:EffectiveContext = $ContextSize
            Update-Ui
            Write-Log "Server healthy PID=$($process.Id) profile=$ProfileKey ngl=$GpuLayers ctx=$ContextSize"
            return $true
        }
        Start-Sleep -Milliseconds 1000
    }
    Write-Log "Launch attempt timed out or process exited: profile=$ProfileKey ngl=$GpuLayers ctx=$ContextSize"
    try { if (-not $process.HasExited) { Stop-ExactProcess $process.Id } } catch { }
    try { $process.Dispose() } catch { }
    $script:ServerProc = $null
    return $false
}

function Get-StartupAttempts([string]$ProfileKey) {
    $profile = Get-Profile $ProfileKey
    $primary = if ($null -ne $profile.defaultGpuLayers) { [int]$profile.defaultGpuLayers } else { 999 }
    $normalContext = if ($null -ne $profile.contextSize) { [int]$profile.contextSize } else { 4096 }
    $layerCandidates = @(if ($profile.gpuLayerCandidates) { $profile.gpuLayerCandidates | ForEach-Object { [int]$_ } } else { @($primary) })
    $fallbackContexts = @(if ($profile.fallbackContexts) { $profile.fallbackContexts | ForEach-Object { [int]$_ } } else { @($normalContext) })
    $attempts = @(@{ gpuLayers = $primary; context = $normalContext })

    for ($i = 0; $i -lt [Math]::Max($layerCandidates.Count, $fallbackContexts.Count); $i++) {
        $candidate = if ($i -lt $layerCandidates.Count) { $layerCandidates[$i] } else { $primary }
        $context = if ($i -lt $fallbackContexts.Count) { $fallbackContexts[$i] } else { $normalContext }
        $duplicate = @($attempts | Where-Object { $_.gpuLayers -eq $candidate -and $_.context -eq $context }).Count -gt 0
        if (-not $duplicate) { $attempts += @{ gpuLayers = $candidate; context = $context } }
    }
    return $attempts
}

function Start-Server([string]$ProfileKey) {
    if ($script:State -eq "loading") { return $false }
    $listener = Get-PortOwner
    if ($listener) {
        $matching = @(Get-ExactServerProcesses | Where-Object { $_.Id -eq $listener.OwningProcess })
        if ($matching.Count -gt 0 -and (Test-Health)) {
            $script:AttachedPid = [int]$listener.OwningProcess
            $script:State = "running"
            $script:ActiveProfile = $ProfileKey
            Update-Ui
            Write-Log "Attached to existing matching server PID=$($script:AttachedPid)"
            return $true
        }
        if (Wait-PortReleased 4) {
            # Port cleared, continue
        } else {
            Show-Notice "Port $(Get-Port) is occupied by another application." "Startup Failed" ([System.Windows.Forms.ToolTipIcon]::Error)
            return $false
        }
    }

    $script:State = "loading"
    $script:ActiveProfile = $ProfileKey
    Update-Ui
    foreach ($attempt in (Get-StartupAttempts $ProfileKey)) {
        if (Start-OneAttempt $ProfileKey ([int]$attempt.gpuLayers) ([int]$attempt.context)) {
            $profileName = Get-ProfileName $ProfileKey
            Show-Notice "$profileName is ready on port $(Get-Port)." "LlamaTray Ready"
            return $true
        }
    }
    $script:State = "stopped"
    $script:ActiveProfile = $null
    Update-Ui
    Show-Notice "All startup attempts failed. Please check server.log and tray.log." "Startup Failed" ([System.Windows.Forms.ToolTipIcon]::Error)
    return $false
}

function Update-Ui {
    $profileName = Get-ProfileName $script:ActiveProfile
    $details = if ($script:State -eq "running") { "GPU $script:EffectiveGpuLayers / Ctx $script:EffectiveContext / Port $(Get-Port)" } else { "Port $(Get-Port)" }
    $text = "LlamaTray: $profileName [$($script:State)] - $details"
    if ($text.Length -gt 63) { $text = $text.Substring(0, 63) }
    if ($script:NotifyIcon) { try { $script:NotifyIcon.Text = $text } catch { } }
    if ($script:StatusItem) { try { $script:StatusItem.Text = "Status: $profileName ($($script:State)) - $details" } catch { } }

    foreach ($key in $script:ProfileMenuItems.Keys) {
        $item = $script:ProfileMenuItems[$key]
        $item.Checked = ($script:State -eq "running" -and $script:ActiveProfile -eq $key)
    }
    if ($script:AutostartMenuItem) {
        $script:AutostartMenuItem.Checked = Test-AutostartEnabled
    }
}

function Confirm-Switch([string]$TargetProfile) {
    if ($script:State -eq "stopped") { return $true }
    $targetName = Get-ProfileName $TargetProfile
    $message = "Switching to '$targetName' requires restarting the model server. Active server-side KV memory will be reset. Proceed?"
    $result = [System.Windows.Forms.MessageBox]::Show($message, "Confirm Profile Switch", [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Question)
    return $result -eq [System.Windows.Forms.DialogResult]::Yes
}

function Switch-Profile([string]$TargetProfile) {
    if ($script:ActiveProfile -eq $TargetProfile -and $script:State -eq "running") { return }
    if (-not (Confirm-Switch $TargetProfile)) { return }
    if ($script:State -ne "stopped") { Stop-Server }
    [void](Start-Server $TargetProfile)
}

function Get-AutostartShortcutPath {
    $startupDir = [System.Environment]::GetFolderPath([System.Environment+SpecialFolder]::Startup)
    return (Join-Path $startupDir "LlamaTray.lnk")
}

function Test-AutostartEnabled {
    return (Test-Path -LiteralPath (Get-AutostartShortcutPath) -PathType Leaf)
}

function Toggle-Autostart {
    $shortcutPath = Get-AutostartShortcutPath
    if (Test-AutostartEnabled) {
        Remove-Item -LiteralPath $shortcutPath -Force -ErrorAction SilentlyContinue
        Show-Notice "Disabled Windows startup launch." "Autostart"
    } else {
        $wsh = New-Object -ComObject WScript.Shell
        $sc = $wsh.CreateShortcut($shortcutPath)
        $sc.TargetPath = "wscript.exe"
        $sc.Arguments = "`"" + (Join-Path $script:BaseDir "start-tray.vbs") + "`""
        $sc.WorkingDirectory = $script:BaseDir
        $sc.Description = "LlamaTray - llama.cpp System Tray Assistant"
        $sc.IconLocation = if (Test-Path -LiteralPath $script:DefaultIconPath) { $script:DefaultIconPath } else { "" }
        $sc.Save()
        Show-Notice "Enabled Windows startup launch." "Autostart"
    }
    Update-Ui
}

function Open-WebUi {
    $url = "http://$(Get-LocalHost):$(Get-Port)"
    Start-Process $url
}

# Single-instance guard
$createdNew = $false
$script:Mutex = [Threading.Mutex]::new($true, "Local\LlamaTrayManager", [ref]$createdNew)
if (-not $createdNew) {
    if (Test-Health) {
        Open-WebUi
    } else {
        [void][System.Windows.Forms.MessageBox]::Show("LlamaTray is already running. You can manage it via the taskbar notification tray.", "LlamaTray", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Information)
    }
    exit 0
}

try {
    if ($SelfTest) {
        $testProfile = if ($StartProfile) { $StartProfile } elseif ($script:Cfg.defaultProfile) { [string]$script:Cfg.defaultProfile } else { ($script:Cfg.profiles.PSObject.Properties | Select-Object -First 1).Name }
        $ok = Start-Server $testProfile
        if ($ok) { $ok = Test-Inference ([string](Get-Profile $testProfile).alias) }
        Stop-Server
        if (-not $ok) { exit 1 }
        Write-Host "SelfTest OK"
        exit 0
    }

    $script:NotifyIcon = New-Object System.Windows.Forms.NotifyIcon
    $script:NotifyIcon.Icon = Get-TrayIcon
    $script:NotifyIcon.Visible = $true
    $menu = New-Object System.Windows.Forms.ContextMenuStrip

    function Add-MenuItem([string]$Text, [scriptblock]$Action) {
        $item = New-Object System.Windows.Forms.ToolStripMenuItem
        $item.Text = $Text
        $item.add_Click({ try { & $Action } catch { Show-Notice $_.Exception.Message "Error" ([System.Windows.Forms.ToolTipIcon]::Error) } }.GetNewClosure())
        [void]$menu.Items.Add($item)
        return $item
    }

    $script:StatusItem = Add-MenuItem "Status: Initializing..." { }
    $script:StatusItem.Enabled = $false
    [void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
    [void](Add-MenuItem "🌐 Open Web UI (Browser)" { Open-WebUi })
    [void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))

    # Dynamically build profiles submenu / items
    if ($script:Cfg.profiles) {
        $profilesHeader = New-Object System.Windows.Forms.ToolStripMenuItem("🚀 Switch Profile")
        foreach ($prop in $script:Cfg.profiles.PSObject.Properties) {
            $key = $prop.Name
            $name = if ($prop.Value.displayName) { [string]$prop.Value.displayName } else { $key }
            $pItem = New-Object System.Windows.Forms.ToolStripMenuItem($name)
            $pKey = $key
            $pItem.add_Click({ Switch-Profile $pKey }.GetNewClosure())
            [void]$profilesHeader.DropDownItems.Add($pItem)
            $script:ProfileMenuItems[$key] = $pItem
        }
        [void]$menu.Items.Add($profilesHeader)
    }

    [void](Add-MenuItem "🔄 Restart Current Model" {
        $prof = if ($script:ActiveProfile) { $script:ActiveProfile } elseif ($script:Cfg.defaultProfile) { [string]$script:Cfg.defaultProfile } else { ($script:Cfg.profiles.PSObject.Properties | Select-Object -First 1).Name }
        Stop-Server
        [void](Start-Server $prof)
    })
    [void](Add-MenuItem "⏹️ Stop Server (Keep Tray)" { Stop-Server })
    [void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))

    [void](Add-MenuItem "📄 Open Server Log" {
        if (-not (Test-Path -LiteralPath $script:ServerLog)) { New-Item -ItemType File -Path $script:ServerLog | Out-Null }
        Start-Process notepad.exe $script:ServerLog
    })
    [void](Add-MenuItem "⚙️ Edit config.json" {
        Start-Process notepad.exe $script:ConfigPath
    })
    
    $script:AutostartMenuItem = Add-MenuItem "⚡ Start with Windows" { Toggle-Autostart }
    $script:AutostartMenuItem.Checked = Test-AutostartEnabled

    [void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
    [void](Add-MenuItem "❌ Exit LlamaTray & Stop Server" {
        $script:Timer.Stop()
        Stop-Server
        $script:NotifyIcon.Visible = $false
        $script:NotifyIcon.Dispose()
        [System.Windows.Forms.Application]::Exit()
    })

    $script:NotifyIcon.ContextMenuStrip = $menu
    $script:NotifyIcon.add_MouseDoubleClick({
        if ($_.Button -eq [System.Windows.Forms.MouseButtons]::Left) {
            if (Test-Health) { Open-WebUi }
        }
    })

    $script:Timer = New-Object System.Windows.Forms.Timer
    $script:Timer.Interval = 3000
    $script:Timer.add_Tick({
        if ($script:State -eq "running" -and -not (Test-Health)) {
            Write-Log "Server health lost"
            $script:State = "stopped"
            $script:ServerProc = $null
            $script:AttachedPid = $null
            Update-Ui
        }
    })
    $script:Timer.Start()
    Update-Ui

    $initialProfile = if ($StartProfile) { $StartProfile } elseif ($script:Cfg.defaultProfile) { [string]$script:Cfg.defaultProfile } else { ($script:Cfg.profiles.PSObject.Properties | Select-Object -First 1).Name }
    Write-Log "LlamaTray started. Initial profile: $initialProfile"
    [void](Start-Server $initialProfile)

    $script:AppContext = New-Object System.Windows.Forms.ApplicationContext
    [System.Windows.Forms.Application]::Run($script:AppContext)
} finally {
    if ($script:NotifyIcon) { try { $script:NotifyIcon.Visible = $false; $script:NotifyIcon.Dispose() } catch { } }
    if ($script:Mutex) { try { $script:Mutex.ReleaseMutex(); $script:Mutex.Dispose() } catch { } }
}
