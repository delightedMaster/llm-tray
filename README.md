# LLM-Tray

> **Ultra-lightweight, zero-dependency Windows system tray companion for [Basalt](https://github.com/jesdga95/basalt) and [llama.cpp](https://github.com/ggml-org/llama.cpp) (`llama-server`).**  
> *专为 Windows 与 Basalt / llama.cpp 打造的极简、零依赖系统托盘管家。*

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)
[![Platform: Windows](https://img.shields.io/badge/Platform-Windows%2010%2B%20%2F%2011-blue.svg)](https://microsoft.com/windows)
[![No External Runtime](https://img.shields.io/badge/Dependencies-Zero%20(Pure%20PowerShell%20%2B%20WinForms)-green.svg)](#features)

*(Previously `llama-tray` — existing `llama-tray.ps1` calls and `llama.cpp` configs remain fully supported.)*

---

[English](#english) | [中文说明](#中文说明)

---

<a name="english"></a>
## Features

- **Zero External Dependencies**: Built purely on Windows PowerShell 5.1+ and .NET WinForms.
- **Dual-Engine Support (`basalt` & `llama`)**: Set `"engine"` globally or per profile so a single tray menu can switch seamlessly between `.basalt` packs (Blackwell / NVFP4 / STQ) and `.gguf` models (`llama-server`).
- **Clean Process-Tree Exit**: Terminates the full spawned process tree (`cmd` → `basalt.exe` → `python` → CUDA engine) so exiting the tray or switching profiles frees **100% of VRAM, RAM, and port**.
- **Engine-Aware Health Polling**: Reads Basalt's `/health` JSON (`loaded` / `loading` / `percent`) and displays live load progress in the tray tooltip; stays compatible with `llama-server`'s HTTP 200 `/health`.
- **One-Click Profile Switching & Auto-Fallback**: Switch between context sizes, reasoning efforts (`none` / `low` / `high` / `xhigh`), drafters (`mtp` / `dflash2`), or backends right from the tray menu.
- **Combined Log Capture**: Captures both `basalt serve` stdout/stderr and `llama-server` logs into rotating `server.log`, with separate `tray.log`.
- **Instant Web UI & Autostart**: Double-click the tray icon to open the Web UI, toggle Windows startup from the menu, and keep using `llama-tray.ps1` via the compatibility shim.

---

## Quick Start

1. Place this folder next to your Basalt or `llama.cpp` directory (or set absolute paths in `config.json`).
2. Copy `config.example.json` to `config.json` and edit `basaltExe` / `llamaExe` and `profiles`.
3. Double-click **`start-tray.cmd`** (or **`start-tray.vbs`**) to run silently in the background.
4. Right-click the tray icon to switch profiles, view logs, stop the server, or **Exit LLM-Tray & Stop Server** (releases GPU memory immediately).

### Headless Self-Test

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\llm-tray.ps1 -SelfTest
```

Starts the default profile, waits for health, runs a tiny `/v1/chat/completions` check, terminates the entire process tree, and verifies the port is released.

---

## Configuration Reference (`config.json`)

| Option | Type | Description |
| :--- | :--- | :--- |
| `engine` | `string` | Default backend: `"basalt"` or `"llama"` (auto-inferred from `.basalt` if omitted). |
| `basaltExe` | `string` | Path to `basalt.exe`. Auto-detects if omitted. |
| `llamaExe` / `serverExe` | `string` | Path to `llama-server.exe`. Auto-detects if omitted. |
| `host` / `port` | `string` / `number` | Listen address & port (default `127.0.0.1:8080`). |
| `defaultProfile` | `string` | Profile launched automatically on startup. |
| `basaltCommon` | `object` | Shared defaults for Basalt profiles (`maxRunning`, `kv`, `kvResident`, `pleIo`, `drafter`, `reasoningEffort`, `ramReserveMiB`, `vramReserveMiB`, `vision`, `temperature`, `topP`, `topK`, `minP`). |
| `common` | `object` | Shared defaults for `llama.cpp` profiles (`loadMode`, `flashAttention`, `cacheTypeK/V`, `outputTokens`, `parallel`, `startupTimeoutSeconds`). |
| `profiles` | `object` | Named profiles; each profile can override `engine`, `model`, `alias`, `contextSize`, `fallbackContexts`, `extraArgs`, and any engine-specific option. |

---

<a name="中文说明"></a>
## 中文说明

由 **`llama-tray`** 扩展而来，同时原生支持 **[Basalt](https://github.com/jesdga95/basalt)** 和 **[llama.cpp](https://github.com/ggml-org/llama.cpp)**（保留 `llama-tray.ps1` 兼容入口，旧配置无需改动）。

### 核心亮点

1. **双引擎混用**：同一个托盘菜单里可同时配置 `basalt`（`.basalt`）和 `llama`（`.gguf`）预设，一键切换不同上下文、思考等级（`none`/`low`/`high`）或草稿器（`mtp`/`dflash2`）。
2. **彻底退出不残留显存**：针对 `basalt.exe serve` 会拉起 Python 服务 + CUDA 推理子进程的特点，实现了 `Stop-ProcessTree` 进程树递归清理 + 端口释放等待，退出托盘时 100% 释放显存、内存与端口。
3. **精准健康检测与进度显示**：解析 Basalt `/health` 返回的 `loaded` / `percent` 字段，加载期间在托盘悬浮提示中显示状态，不会误判提前就绪。
4. **纯原生零依赖**：仅依赖 Windows 内置 PowerShell 5.1+ 和 .NET WinForms，无需额外运行时。

### 项目结构

```text
llm-tray/
├── assets/llama.ico                 # 默认托盘图标
├── scripts/
│   ├── create-desktop-shortcut.ps1  # 创建桌面快捷方式 (LLM-Tray.lnk)
│   └── toggle-autostart.ps1         # 切换开机自启动
├── llm-tray.ps1                     # 托盘主程序（Basalt + llama.cpp 双引擎）
├── llama-tray.ps1                   # 兼容转发入口
├── start-tray.vbs                   # 静默后台启动器
├── start-tray.cmd                   # 双击启动脚本
├── config.example.json              # 双引擎配置模板
├── config.json                      # 本地运行时配置
├── LICENSE                          # MIT 许可证
└── README.md
```

### 快速开始

```powershell
git clone https://github.com/delightedMaster/llm-tray.git
```

复制 `config.example.json` 为 `config.json`（首次启动也会自动复制），配置好 `basaltExe` / `llamaExe` 和模型路径后双击 `start-tray.cmd` 即可。

---

## License

Distributed under the **MIT License**. See [LICENSE](LICENSE) for more information.
