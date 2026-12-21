# LLM-Tray - Lightweight Windows System Tray Manager for Basalt & llama.cpp
# Zero-dependency: Built with native PowerShell 5.1+ & .NET Windows Forms
param(
    [switch]$SelfTest,
    [string]$StartProfile = ""
)

$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$script:AppName = "LLM-Tray"
$script:BaseDir = $PSScriptRoot
$script:ConfigPath = Join-Path $script:BaseDir "config.json"
$script:ServerLog = Join-Path $script:BaseDir "server.log"
$script:TrayLog = Join-Path $script:BaseDir "tray.log"
$script:DefaultIconPath = Join-Path $script:BaseDir "assets\llama.ico"
$script:ServerProc = $null
$script:AttachedPid = $null
$script:State = "stopped"
$script:LoadPercent = $null
$script:ActiveProfile = $null
$script:ActiveEngine = $null
$script:EffectiveGpuLayers = $null
$script:EffectiveContext = $null
$script:NotifyIcon = $null
$script:Mutex = $null
$script:AppContext = $null
$script:ProfileMenuItems = @{}
$script:AutostartMenuItem = $null
$script:StatusItem = $null
$script:Timer = $null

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

function Get-ProfileEngine([string]$ProfileKey) {
    if ($ProfileKey) {
        $p = Get-Profile $ProfileKey
        if ($p.engine) { return ([string]$p.engine).ToLowerInvariant() }
    }
    if ($script:Cfg.engine) { return ([string]$script:Cfg.engine).ToLowerInvariant() }
    # Auto-infer from model extension if omitted
    if ($ProfileKey) {
        $modelPath = Get-ModelPath $ProfileKey
        if ($modelPath -match '\.basalt$') { return "basalt" }
    }
    return "llama"
}

function Find-ServerExe([string]$ProfileKey) {
    $engine = Get-ProfileEngine $ProfileKey
    $profile = if ($ProfileKey) { Get-Profile $ProfileKey } else { $null }

    if ($profile -and $profile.serverExe) {
        $resolved = Resolve-AppPath ([string]$profile.serverExe)
        if (Test-Path -LiteralPath $resolved -PathType Leaf) { return $resolved }
    }

    if ($engine -eq "basalt") {
        if ($script:Cfg.basaltExe) {
            $resolved = Resolve-AppPath ([string]$script:Cfg.basaltExe)
            if (Test-Path -LiteralPath $resolved -PathType Leaf) { return $resolved }
        }
        $candidates = @(
            (Join-Path $script:BaseDir "basalt.exe"),
            (Join-Path $script:BaseDir "bin\basalt.exe"),
            (Join-Path $script:BaseDir "..\basalt.exe"),
            (Join-Path $script:BaseDir "..\bin\basalt.exe")
        )
        foreach ($c in $candidates) {
            if (Test-Path -LiteralPath $c -PathType Leaf) { return [System.IO.Path]::GetFullPath($c) }
        }
        $pathCmd = Get-Command "basalt.exe" -ErrorAction SilentlyContinue
        if ($pathCmd) { return $pathCmd.Source }
        return ""
    }

    # Default: llama.cpp / llama-server
    if ($script:Cfg.llamaExe) {
        $resolved = Resolve-AppPath ([string]$script:Cfg.llamaExe)
        if (Test-Path -LiteralPath $resolved -PathType Leaf) { return $resolved }
    }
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

function Show-Notice([string]$Message, [string]$Title = $script:AppName, [System.Windows.Forms.ToolTipIcon]$Icon = [System.Windows.Forms.ToolTipIcon]::Info) {
    Write-Log $Message
    if ($script:NotifyIcon) {
        try { $script:NotifyIcon.ShowBalloonTip(5000, $Title, $Message, $Icon) } catch { }
    } elseif (-not $SelfTest) {
        [void][System.Windows.Forms.MessageBox]::Show($Message, $Title)
    }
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

function Get-CommonOrProfile([string]$ProfileKey, [string]$Field, $Default = $null) {
    $profile = Get-Profile $ProfileKey
    if ($null -ne $profile.$Field -and "$($profile.$Field)" -ne "") { return $profile.$Field }
    if ($script:Cfg.common -and $null -ne $script:Cfg.common.$Field -and "$($script:Cfg.common.$Field)" -ne "") { return $script:Cfg.common.$Field }
    return $Default
}

function Get-BasaltCommonOrProfile([string]$ProfileKey, [string]$Field, $Default = $null) {
    $profile = Get-Profile $ProfileKey
    if ($null -ne $profile.$Field -and "$($profile.$Field)" -ne "") { return $profile.$Field }
    if ($script:Cfg.basaltCommon -and $null -ne $script:Cfg.basaltCommon.$Field -and "$($script:Cfg.basaltCommon.$Field)" -ne "") { return $script:Cfg.basaltCommon.$Field }
    if ($script:Cfg.common -and $null -ne $script:Cfg.common.$Field -and "$($script:Cfg.common.$Field)" -ne "") { return $script:Cfg.common.$Field }
    return $Default
}

function Test-ServerLogPolicy([string]$Engine) {
    if (-not (Test-Path -LiteralPath $script:ServerLog -PathType Leaf)) { return $true }
    try {
        if ($Engine -eq "llama") {
            $tail = (Get-Content -LiteralPath $script:ServerLog -Tail 180 -Encoding UTF8 -ErrorAction Stop) -join "`n"
            if ($tail -match '(?i)(failed\s+to\s+.*mlock|mlock.*(failed|error)|cannot\s+.*mlock|failed\s+to\s+.*mmap|rpc.*(failed|error))') {
                Write-Log "load policy check failed: mlock or RPC error detected in server log"
                return $false
            }
        }
    } catch { }
    return $true
}

function Test-RequiredFiles([string]$ProfileKey) {
    $engine = Get-ProfileEngine $ProfileKey
    $serverExe = Find-ServerExe $ProfileKey
    if (-not $serverExe) {
        $hint = if ($engine -eq "basalt") { "basaltExe" } else { "llamaExe / serverExe" }
        throw "$engine executable not found. Please specify '$hint' in config.json"
    }
    $modelPath = Get-ModelPath $ProfileKey
    if (-not (Test-Path -LiteralPath $modelPath -PathType Leaf)) { throw "Model file not found: $modelPath" }
    if ($engine -eq "llama") {
        $mmproj = Get-MmprojPath $ProfileKey
        if ($mmproj -and -not (Test-Path -LiteralPath $mmproj -PathType Leaf)) {
            throw "Vision projector file not found: $mmproj"
        }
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

function Get-HealthStatus {
    # Returns hashtable: @{ ok = bool; loading = bool; percent = $null|double; service = string }
    try {
        $uri = "http://$(Get-LocalHost):$(Get-Port)/health"
        $response = Invoke-WebRequest -UseBasicParsing -Uri $uri -TimeoutSec 3
        if ($response.StatusCode -ne 200) {
            return @{ ok = $false; loading = $false; percent = $null; service = "" }
        }
        try {
            $json = $response.Content | ConvertFrom-Json
            if ($null -ne $json.loaded) {
                $pct = if ($null -ne $json.percent) { [double]$json.percent } else { $null }
                return @{
                    ok      = [bool]$json.loaded
                    loading = [bool]$json.loading -or (-not [bool]$json.loaded)
                    percent = $pct
                    service = [string]$json.service
                }
            }
        } catch { }
        return @{ ok = $true; loading = $false; percent = $null; service = "llama" }
    } catch {
        return @{ ok = $false; loading = $false; percent = $null; service = "" }
    }
}

function Test-Health {
    return (Get-HealthStatus).ok
}

function Test-Inference([string]$Alias) {
    try {
        $body = @{
            model            = $Alias
            messages         = @(@{ role = "user"; content = "Reply with OK only." })
            max_tokens       = 16
            temperature      = 0
            reasoning_effort = "none"
        } | ConvertTo-Json -Depth 5
        $uri = "http://$(Get-LocalHost):$(Get-Port)/v1/chat/completions"
        $response = Invoke-RestMethod -Uri $uri -Method Post -ContentType "application/json" -Body $body -TimeoutSec 60
        $msg = $response.choices[0].message
        return ($null -ne $msg.content) -or ($null -ne $msg.reasoning_content)
    } catch {
        Write-Log ("Inference test error: " + $_.Exception.Message)
        return $false
    }
}

function Get-PortOwner {
    try {
        return Get-NetTCPConnection -State Listen -LocalPort (Get-Port) -ErrorAction Stop | Select-Object -First 1
    } catch { return $null }
}

function Get-ProcessInfo([int]$ProcessId) {
    try {
        return Get-CimInstance Win32_Process -Filter "ProcessId=$ProcessId" -ErrorAction Stop
    } catch { return $null }
}

function Test-IsManagedProcess([int]$ProcessId) {
    $info = Get-ProcessInfo $ProcessId
    if (-not $info) { return $false }
    $name = [string]$info.Name
    $cmd = [string]$info.CommandLine
    if ($name -match '^(llama-server|basalt)\.exe$') { return $true }
    if ($name -match '^python(w)?\.exe$' -and $cmd -match 'serve[\\/]server\.py') { return $true }
    return $false
}

function Get-ProcessRoot([int]$ProcessId) {
    # Walk up parent chain while parent is still one of our wrapper/launcher processes (basalt.exe / cmd.exe)
    $cur = $ProcessId
    for ($i = 0; $i -lt 5; $i++) {
        $info = Get-ProcessInfo $cur
        if (-not $info -or -not $info.ParentProcessId -or $info.ParentProcessId -le 0) { break }
        $parent = Get-ProcessInfo ([int]$info.ParentProcessId)
        if (-not $parent) { break }
        $pName = [string]$parent.Name
        $pCmd = [string]$parent.CommandLine
        if ($pName -match '^basalt\.exe$' -and $pCmd -match '\bserve\b') {
            $cur = [int]$parent.ProcessId
            continue
        }
        if ($pName -match '^cmd\.exe$' -and $pCmd -match 'basalt\.exe') {
            $cur = [int]$parent.ProcessId
            continue
        }
        break
    }
    return $cur
}

function Get-DescendantPids([int]$RootPid) {
    $all = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Select-Object ProcessId, ParentProcessId)
    $byParent = @{}
    foreach ($p in $all) {
        $pp = [int]$p.ParentProcessId
        if (-not $byParent.ContainsKey($pp)) { $byParent[$pp] = New-Object System.Collections.Generic.List[int] }
        $byParent[$pp].Add([int]$p.ProcessId)
    }
    $result = New-Object System.Collections.Generic.List[int]
    $visited = @{}
    $stack = New-Object System.Collections.Generic.Stack[int]
    $stack.Push($RootPid)
    while ($stack.Count -gt 0) {
        $cur = $stack.Pop()
        if ($visited.ContainsKey($cur)) { continue }
        $visited[$cur] = $true
        $result.Add($cur)
        if ($byParent.ContainsKey($cur)) {
            foreach ($child in $byParent[$cur]) { $stack.Push($child) }
        }
    }
    # Reverse so children are terminated before parents
    $arr = $result.ToArray()
    [array]::Reverse($arr)
    return $arr
}

function Stop-ProcessTree([int]$RootPid) {
    if ($RootPid -le 0) { return }
    Write-Log "Stopping process tree rooted at PID=$RootPid"
    try {
        $pids = Get-DescendantPids $RootPid
        foreach ($id in $pids) {
            if ($id -le 0 -or $id -eq $PID) { continue }
            Stop-Process -Id $id -Force -ErrorAction SilentlyContinue
        }
    } catch { }
    try {
        if (Get-Process -Id $RootPid -ErrorAction SilentlyContinue) {
            & taskkill.exe /PID $RootPid /T /F 2>&1 | Out-Null
        }
    } catch { }
    try { Wait-Process -Id $RootPid -Timeout 10 -ErrorAction SilentlyContinue } catch { }
}

function Wait-PortReleased([int]$TimeoutSeconds = 10) {
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        if (-not (Get-PortOwner)) { return $true }
        Start-Sleep -Milliseconds 300
    }
    return ($null -eq (Get-PortOwner))
}

function Stop-Server {
    Write-Log "Stopping server..."
    if ($script:ServerProc) {
        try {
            if (-not $script:ServerProc.HasExited) {
                Stop-ProcessTree $script:ServerProc.Id
            } else {
                # Ensure orphaned children (e.g. basalt engine subprocess) are also cleaned
                Stop-ProcessTree $script:ServerProc.Id
            }
        } catch { }
        try { $script:ServerProc.Dispose() } catch { }
    }
    if ($script:AttachedPid) {
        $rootPid = Get-ProcessRoot ([int]$script:AttachedPid)
        Stop-ProcessTree $rootPid
    }
    # Final safety sweep if our port is still owned by a managed engine process
    $owner = Get-PortOwner
    if ($owner -and (Test-IsManagedProcess ([int]$owner.OwningProcess))) {
        $rootPid = Get-ProcessRoot ([int]$owner.OwningProcess)
        Stop-ProcessTree $rootPid
    }
    $script:ServerProc = $null
    $script:AttachedPid = $null
    $script:State = "stopped"
    $script:LoadPercent = $null
    $script:ActiveProfile = $null
    $script:ActiveEngine = $null
    $script:EffectiveGpuLayers = $null
    $script:EffectiveContext = $null
    Update-Ui
    [void](Wait-PortReleased 10)
}

function Quote-Argument([string]$Value) {
    if ($Value -notmatch '[\s"]') { return $Value }
    return '"' + ($Value -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"'
}

function Build-LlamaArguments([string]$ProfileKey, [int]$GpuLayers, [int]$ContextSize) {
    $profile = Get-Profile $ProfileKey
    $loadMode = [string](Get-CommonOrProfile $ProfileKey "loadMode" "mlock")
    $flashAttn = [string](Get-CommonOrProfile $ProfileKey "flashAttention" "on")
    $cacheK = [string](Get-CommonOrProfile $ProfileKey "cacheTypeK" "q8_0")
    $cacheV = [string](Get-CommonOrProfile $ProfileKey "cacheTypeV" "q8_0")
    $cpuMoeLayers = [int](Get-CommonOrProfile $ProfileKey "cpuMoeLayers" 0)
    $outputTokens = [string](Get-CommonOrProfile $ProfileKey "outputTokens" "4096")
    $parallel = [string](Get-CommonOrProfile $ProfileKey "parallel" "1")
    $alias = if ($profile.alias) { [string]$profile.alias } else { $ProfileKey }
    $listenHost = if ($script:Cfg.host) { [string]$script:Cfg.host } else { "127.0.0.1" }
    $port = [string](Get-Port)

    $arguments = @(
        "-m", (Get-ModelPath $ProfileKey),
        "-ngl", [string]$GpuLayers,
        "-c", [string]$ContextSize,
        "-n", $outputTokens,
        "--parallel", $parallel,
        "--load-mode", $loadMode,
        "--flash-attn", $flashAttn,
        "--cache-type-k", $cacheK,
        "--cache-type-v", $cacheV,
        "--alias", $alias,
        "--host", $listenHost,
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
        foreach ($arg in $profile.extraArgs) { $arguments += [string]$arg }
    }
    return $arguments
}

function Build-BasaltArguments([string]$ProfileKey, [int]$ContextSize) {
    $profile = Get-Profile $ProfileKey
    $alias = if ($profile.alias) { [string]$profile.alias } else { $ProfileKey }
    $listenHost = if ($script:Cfg.host) { [string]$script:Cfg.host } else { "127.0.0.1" }
    $port = [string](Get-Port)

    $arguments = @(
        "serve",
        "--model", (Get-ModelPath $ProfileKey),
        "--host", $listenHost,
        "--port", $port,
        "--alias", $alias,
        "--max-context", [string]$ContextSize,
        "--max-running", [string](Get-BasaltCommonOrProfile $ProfileKey "maxRunning" 1)
    )

    $kv = Get-BasaltCommonOrProfile $ProfileKey "kv" $null
    if ($kv) { $arguments += @("--kv", [string]$kv) }

    $kvResident = Get-BasaltCommonOrProfile $ProfileKey "kvResident" $null
    if ($null -ne $kvResident -and [int]$kvResident -gt 0) {
        $arguments += @("--kv-resident", [string]$kvResident)
    }

    $pleIo = Get-BasaltCommonOrProfile $ProfileKey "pleIo" $null
    if ($pleIo) { $arguments += @("--ple-io", [string]$pleIo) }

    $drafter = Get-BasaltCommonOrProfile $ProfileKey "drafter" $null
    if ($drafter) { $arguments += @("--drafter", [string]$drafter) }

    $reasoningEffort = Get-BasaltCommonOrProfile $ProfileKey "reasoningEffort" $null
    if ($reasoningEffort) { $arguments += @("--reasoning-effort", [string]$reasoningEffort) }

    $reasoningBudget = Get-BasaltCommonOrProfile $ProfileKey "reasoningBudgetTokens" $null
    if ($null -ne $reasoningBudget -and [int]$reasoningBudget -gt 0) {
        $arguments += @("--reasoning-budget-tokens", [string]$reasoningBudget)
    }

    $ramReserve = Get-BasaltCommonOrProfile $ProfileKey "ramReserveMiB" $null
    if ($null -ne $ramReserve -and [int]$ramReserve -ge 0) {
        $arguments += @("--ram-reserve-mib", [string]$ramReserve)
    }

    $vramReserve = Get-BasaltCommonOrProfile $ProfileKey "vramReserveMiB" $null
    if ($null -ne $vramReserve -and [int]$vramReserve -ge 0) {
        $arguments += @("--vram-reserve-mib", [string]$vramReserve)
    }

    $vision = Get-BasaltCommonOrProfile $ProfileKey "vision" $null
    if ($vision -is [bool]) {
        if ($vision) { $arguments += "--vision" }
    } elseif ($vision) {
        $arguments += @("--vision", [string]$vision)
    }

    $apiKey = Get-BasaltCommonOrProfile $ProfileKey "apiKey" $null
    if ($apiKey) { $arguments += @("--api-key", [string]$apiKey) }

    $temp = Get-BasaltCommonOrProfile $ProfileKey "temperature" $null
    if ($null -ne $temp) { $arguments += @("--temperature", [string]$temp) }

    $topP = Get-BasaltCommonOrProfile $ProfileKey "topP" $null
    if ($null -ne $topP) { $arguments += @("--top-p", [string]$topP) }

    $topK = Get-BasaltCommonOrProfile $ProfileKey "topK" $null
    if ($null -ne $topK) { $arguments += @("--top-k", [string]$topK) }

    $minP = Get-BasaltCommonOrProfile $ProfileKey "minP" $null
    if ($null -ne $minP) { $arguments += @("--min-p", [string]$minP) }

    if ($profile.extraArgs -and ($profile.extraArgs -is [System.Collections.IEnumerable])) {
        foreach ($arg in $profile.extraArgs) { $arguments += [string]$arg }
    }
    return $arguments
}

function Start-OneAttempt([string]$ProfileKey, [int]$GpuLayers, [int]$ContextSize) {
    Test-RequiredFiles $ProfileKey
    Rotate-Log $script:ServerLog $logMaxSize $logRetained
    $engine = Get-ProfileEngine $ProfileKey
    $serverExe = Find-ServerExe $ProfileKey

    if ($engine -eq "basalt") {
        $argsList = Build-BasaltArguments $ProfileKey $ContextSize
    } else {
        $argsList = Build-LlamaArguments $ProfileKey $GpuLayers $ContextSize
    }
    $argString = (($argsList | ForEach-Object { Quote-Argument ([string]$_) }) -join " ")
    Write-Log "Launch attempt engine=$engine profile=$ProfileKey ngl=$GpuLayers ctx=$ContextSize"
    Write-Log "Command: $serverExe $argString"

    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    if ($engine -eq "basalt") {
        # Capture stdout+stderr cleanly to server.log; Stop-ProcessTree kills cmd -> basalt -> python -> CUDA engine
        $cmdLine = "`"$(Quote-Argument $serverExe) $argString >> $(Quote-Argument $script:ServerLog) 2>&1`""
        $startInfo.FileName = "cmd.exe"
        $startInfo.Arguments = "/d /s /c $cmdLine"
    } else {
        $startInfo.FileName = $serverExe
        $startInfo.Arguments = $argString
    }
    $startInfo.WorkingDirectory = Split-Path -Parent $serverExe
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true

    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $startInfo
    [void]$process.Start()
    $script:ServerProc = $process
    $script:ActiveEngine = $engine

    $timeout = [int](Get-CommonOrProfile $ProfileKey "startupTimeoutSeconds" 180)
    $deadline = (Get-Date).AddSeconds($timeout)
    while ((Get-Date) -lt $deadline) {
        try { if ($process.HasExited) { break } } catch { break }
        $hs = Get-HealthStatus
        if ($hs.loading -and $null -ne $hs.percent) {
            $script:LoadPercent = [math]::Round($hs.percent)
            Update-Ui
        }
        if ($hs.ok) {
            if (-not (Test-ServerLogPolicy $engine)) {
                Show-Notice "Server failed mlock safety check. Terminating process to prevent disk swap." "Startup Failed" ([System.Windows.Forms.ToolTipIcon]::Error)
                Stop-ProcessTree $process.Id
                try { $process.Dispose() } catch { }
                $script:ServerProc = $null
                return $false
            }
            $script:State = "running"
            $script:LoadPercent = $null
            $script:ActiveProfile = $ProfileKey
            $script:ActiveEngine = $engine
            $script:EffectiveGpuLayers = if ($engine -eq "basalt") { $null } else { $GpuLayers }
            $script:EffectiveContext = $ContextSize
            Update-Ui
            Write-Log "Server healthy PID=$($process.Id) engine=$engine profile=$ProfileKey ctx=$ContextSize"
            return $true
        }
        Start-Sleep -Milliseconds 1000
    }
    Write-Log "Launch attempt timed out or process exited: engine=$engine profile=$ProfileKey ctx=$ContextSize"
    Stop-ProcessTree $process.Id
    try { $process.Dispose() } catch { }
    $script:ServerProc = $null
    $script:LoadPercent = $null
    return $false
}

function Get-StartupAttempts([string]$ProfileKey) {
    $engine = Get-ProfileEngine $ProfileKey
    $profile = Get-Profile $ProfileKey
    $normalContext = if ($null -ne $profile.contextSize) { [int]$profile.contextSize } else { if ($engine -eq "basalt") { 262144 } else { 4096 } }
    $fallbackContexts = @(if ($profile.fallbackContexts) { $profile.fallbackContexts | ForEach-Object { [int]$_ } } else { @($normalContext) })

    if ($engine -eq "basalt") {
        $attempts = @(@{ gpuLayers = 0; context = $normalContext })
        foreach ($ctx in $fallbackContexts) {
            if (@($attempts | Where-Object { $_.context -eq $ctx }).Count -eq 0) {
                $attempts += @{ gpuLayers = 0; context = $ctx }
            }
        }
        return $attempts
    }

    $primary = if ($null -ne $profile.defaultGpuLayers) { [int]$profile.defaultGpuLayers } else { 999 }
    $layerCandidates = @(if ($profile.gpuLayerCandidates) { $profile.gpuLayerCandidates | ForEach-Object { [int]$_ } } else { @($primary) })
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
        if ((Test-IsManagedProcess ([int]$listener.OwningProcess)) -and (Test-Health)) {
            $script:AttachedPid = [int]$listener.OwningProcess
            $script:State = "running"
            $script:ActiveProfile = $ProfileKey
            $script:ActiveEngine = Get-ProfileEngine $ProfileKey
            $script:EffectiveContext = (Get-Profile $ProfileKey).contextSize
            Update-Ui
            Write-Log "Attached to existing matching server PID=$($script:AttachedPid)"
            return $true
        }
        if (-not (Wait-PortReleased 4)) {
            Show-Notice "Port $(Get-Port) is occupied by another application." "Startup Failed" ([System.Windows.Forms.ToolTipIcon]::Error)
            return $false
        }
    }

    $script:State = "loading"
    $script:LoadPercent = $null
    $script:ActiveProfile = $ProfileKey
    $script:ActiveEngine = Get-ProfileEngine $ProfileKey
    Update-Ui
    foreach ($attempt in (Get-StartupAttempts $ProfileKey)) {
        if (Start-OneAttempt $ProfileKey ([int]$attempt.gpuLayers) ([int]$attempt.context)) {
            $profileName = Get-ProfileName $ProfileKey
            Show-Notice "$profileName is ready on port $(Get-Port)." "$($script:AppName) Ready"
            return $true
        }
    }
    $script:State = "stopped"
    $script:ActiveProfile = $null
    $script:ActiveEngine = $null
    $script:LoadPercent = $null
    Update-Ui
    Show-Notice "All startup attempts failed. Please check server.log and tray.log." "Startup Failed" ([System.Windows.Forms.ToolTipIcon]::Error)
    return $false
}

function Format-ContextLabel($Ctx) {
    if (-not $Ctx) { return "" }
    $n = [int]$Ctx
    if ($n -ge 1048576) { return "$([math]::Round($n/1048576,1))M" }
    if ($n -ge 1024) { return "$([math]::Round($n/1024))K" }
    return "$n"
}

function Update-Ui {
    $profileName = Get-ProfileName $script:ActiveProfile
    $engineTag = if ($script:ActiveEngine) { $script:ActiveEngine } else { "" }
    $stateText = if ($script:State -eq "loading" -and $null -ne $script:LoadPercent) { "loading $($script:LoadPercent)%" } else { $script:State }
    $ctxText = Format-ContextLabel $script:EffectiveContext

    if ($script:State -eq "running") {
        $details = if ($engineTag -eq "basalt") {
            "basalt / Ctx $ctxText / :$(Get-Port)"
        } else {
            "llama / GPU $script:EffectiveGpuLayers / Ctx $ctxText / :$(Get-Port)"
        }
    } else {
        $details = "Port $(Get-Port)"
    }

    $text = "$($script:AppName): $profileName [$stateText] $details"
    if ($text.Length -gt 63) { $text = $text.Substring(0, 63) }
    if ($script:NotifyIcon) { try { $script:NotifyIcon.Text = $text } catch { } }
    if ($script:StatusItem) { try { $script:StatusItem.Text = "Status: $profileName ($stateText) - $details" } catch { } }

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
    return (Join-Path $startupDir "$($script:AppName).lnk")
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
        $sc.Description = "$($script:AppName) - Basalt & llama.cpp System Tray Manager"
        $sc.IconLocation = if (Test-Path -LiteralPath $script:DefaultIconPath) { $script:DefaultIconPath } else { "" }
        $sc.Save()
        Show-Notice "Enabled Windows startup launch." "Autostart"
    }
    Update-Ui
}

function Open-WebUi {
    Start-Process "http://$(Get-LocalHost):$(Get-Port)"
}

# Single-instance guard
$createdNew = $false
$script:Mutex = [Threading.Mutex]::new($true, "Local\LLMTrayManager", [ref]$createdNew)
if (-not $createdNew) {
    if (Test-Health) {
        Open-WebUi
    } else {
        [void][System.Windows.Forms.MessageBox]::Show("$($script:AppName) is already running. Manage it via the system tray icon.", $script:AppName, [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Information)
    }
    exit 0
}

try {
    if ($SelfTest) {
        $testProfile = if ($StartProfile) { $StartProfile } elseif ($script:Cfg.defaultProfile) { [string]$script:Cfg.defaultProfile } else { ($script:Cfg.profiles.PSObject.Properties | Select-Object -First 1).Name }
        $ok = Start-Server $testProfile
        if ($ok) {
            $alias = if ((Get-Profile $testProfile).alias) { [string](Get-Profile $testProfile).alias } else { $testProfile }
            $ok = Test-Inference $alias
        }
        Stop-Server
        $portLeft = Get-PortOwner
        if (-not $ok -or $portLeft) {
            Write-Host "SelfTest FAILED (ok=$ok, portLeft=$($null -ne $portLeft))"
            exit 1
        }
        Write-Host "SelfTest OK (started, inferred, stopped cleanly, port $(Get-Port) released)"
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
    [void](Add-MenuItem "📄 Open Tray Log" {
        if (-not (Test-Path -LiteralPath $script:TrayLog)) { New-Item -ItemType File -Path $script:TrayLog | Out-Null }
        Start-Process notepad.exe $script:TrayLog
    })
    [void](Add-MenuItem "⚙️ Edit config.json" {
        Start-Process notepad.exe $script:ConfigPath
    })

    $script:AutostartMenuItem = Add-MenuItem "⚡ Start with Windows" { Toggle-Autostart }
    $script:AutostartMenuItem.Checked = Test-AutostartEnabled

    [void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
    [void](Add-MenuItem "❌ Exit LLM-Tray & Stop Server" {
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
    Write-Log "$($script:AppName) started. Initial profile: $initialProfile"
    [void](Start-Server $initialProfile)

    $script:AppContext = New-Object System.Windows.Forms.ApplicationContext
    [System.Windows.Forms.Application]::Run($script:AppContext)
} finally {
    if ($script:Timer) { try { $script:Timer.Stop(); $script:Timer.Dispose() } catch { } }
    if ($script:NotifyIcon) { try { $script:NotifyIcon.Visible = $false; $script:NotifyIcon.Dispose() } catch { } }
    if ($script:Mutex) { try { $script:Mutex.ReleaseMutex(); $script:Mutex.Dispose() } catch { } }
}
