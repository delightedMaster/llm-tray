# 🦙 LlamaTray

> **Ultra-lightweight, zero-dependency Windows system tray companion for [llama.cpp](https://github.com/ggml-org/llama.cpp) `llama-server`.**  
> *专为 Windows 与 llama.cpp 设计的极简、零依赖系统托盘管家。*

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)
[![Platform: Windows](https://img.shields.io/badge/Platform-Windows%2010%2B%20%2F%2011-blue.svg)](https://microsoft.com/windows)
[![No External Runtime](https://img.shields.io/badge/Dependencies-Zero%20(Pure%20PowerShell%20%2B%20WinForms)-green.svg)](#features)

---

[English](#english) | [中文说明](#中文说明)

---

<a name="english"></a>
## ✨ Features

- ⚡ **Zero External Dependencies**: Powered entirely by built-in Windows PowerShell (5.1+) and .NET WinForms. No Electron, Python, Node, or third-party runtimes required.
- 🎯 **Direct `llama-server` Control**: Unleash raw `llama.cpp` performance with full access to advanced engine flags (`--load-mode mlock`, `--flash-attn`, `--n-cpu-moe`, `--kv-unified`, `--cache-type-k/v`).
- 🚀 **One-Click Profile Switching**: Define preset profiles in `config.json` (e.g., *Daily Chat*, *128k Coding*, *Multimodal Vision*, *MoE Offloading*) and switch seamlessly from the right-click tray menu.
- 🛡️ **Fail-Safe & Smart Memory Management**:
  - Automatic memory locking (`mlock`) validation to prevent Windows paging models into slow virtual memory.
  - Automatic graceful fallback for GPU layers and context sizes when VRAM is tight.
  - Smart socket cleanup (`Wait-PortReleased`) avoiding port conflicts during rapid mode transitions.
- 🎨 **Customizable Tray Icon**: Use the default bundled llama icon or specify your own `.ico` file in `config.json`.
- ⚡ **Windows Startup Integration**: Toggle autostart on boot with a single click from the tray menu.
- 🌐 **Instant Web UI Access**: Double-click the tray icon or desktop shortcut to jump straight to `http://127.0.0.1:8080` in your default browser.

---

## 📦 Quick Start

### 1. Download & Place Files
Clone or download this repository:
```bash
git clone https://github.com/delightedMaster/llama-tray.git
```
Place `llama-tray` in your `llama.cpp` folder, or point `serverExe` in `config.json` to your `llama-server.exe`.

### 2. Configure Your Models
Copy `config.example.json` to `config.json` (or edit `config.json` directly):
```json
{
  "serverExe": "../llama-server.exe",
  "iconPath": "assets/llama.ico",
  "port": 8080,
  "defaultProfile": "chat",
  "profiles": {
    "chat": {
      "displayName": "💬 General Chat (32k / Low VRAM)",
      "model": "models/my-model-Q4_K_M.gguf",
      "contextSize": 32768,
      "defaultGpuLayers": 999
    },
    "vision": {
      "displayName": "👁️ Vision Mode (Multimodal)",
      "model": "models/my-vision-model-Q4_K_M.gguf",
      "mmproj": "models/mmproj-f16.gguf",
      "contextSize": 32768,
      "defaultGpuLayers": 999
    }
  }
}
```

### 3. Launch LlamaTray
- Double-click **`start-tray.vbs`** or **`start-tray.cmd`** to run silently in the background.
- Look for the llama icon in your Windows System Tray (bottom-right taskbar area).
- Double-click the icon or visit `http://127.0.0.1:8080` to start chatting!

---

## ⚙️ Configuration Reference (`config.json`)

| Option | Type | Description |
| :--- | :--- | :--- |
| `serverExe` | `string` | Path to `llama-server.exe` (relative or absolute). Auto-detects if omitted. |
| `iconPath` | `string` | Custom `.ico` path. Falls back to `assets/llama.ico` if missing. |
| `host` | `string` | Listening address (default: `"127.0.0.1"` or `"0.0.0.0"`). |
| `port` | `number` | Port for the OpenAI-compatible HTTP API and Web UI (default: `8080`). |
| `defaultProfile` | `string` | The profile key to activate automatically on startup. |
| `common` | `object` | Global defaults for engine flags (`loadMode`, `flashAttention`, `cacheTypeK`, `outputTokens`, etc.). |
| `profiles` | `object` | Key-value dictionary of named model profiles. |

### Profile Options

Each profile under `profiles` supports:
- `displayName`: Menu label shown in the tray context menu.
- `model`: Path to model `.gguf`.
- `mmproj`: Path to multimodal projector `.gguf` (optional).
- `contextSize`: Maximum context length (`-c`).
- `defaultGpuLayers`: Number of offloaded GPU layers (`-ngl`).
- `cpuMoeLayers`: Number of MoE layers assigned to CPU (`--n-cpu-moe`).
- `reasoning`: Enable reasoning tokens (`"on"` / `"off"`).
- `batchSize` / `ubatchSize`: Batching parameters (`--batch-size`, `--ubatch-size`).
- `kvUnified`: Enable unified KV memory (`--kv-unified`).
- `fallbackContexts`: Array of fallback context sizes if memory limit is hit.
- `gpuLayerCandidates`: Array of fallback GPU layers for automatic recovery.
- `extraArgs`: Array of arbitrary custom flags passed directly to `llama-server`.

---

<a name="中文说明"></a>
## 🇨🇳 中文说明

### 💡 为什么选择 LlamaTray？

使用官方 `llama.cpp` 原生编译版往往能获得最高的推理性能与最新的特性支持（如 MoE 架构优化、KV 缓存压缩、Flash Attention 等）。但原生的 `llama-server.exe` 只能以控制台黑框形式运行，且在长文本、编程、识图等不同模型/预设之间切换繁琐。

**LlamaTray** 是一个专为 Windows 打造的轻量级系统托盘管家：
1. **纯原生零依赖**：基于 Windows 内置 PowerShell 5.1+ 与 .NET WinForms，免安装任何环境，解压即用。
2. **多场景一键热切**：在托盘菜单中轻松切换日常轻量模式、128k 长文本模式、视觉模型等。
3. **大模型专属保护**：
   - 自动校验 `mlock` 内存锁定，防止模型被 Windows 调度进慢速虚拟内存。
   - 具备端口释放等待机制（`Wait-PortReleased`），杜绝 Windows 网络端口滞后释放导致的切换冲突。
   - 显存超限自动回退重试机制。
4. **个性化定制**：支持自定义托盘图标（`.ico` 文件）与开机自启动。

---

## 🛠️ 项目结构

```text
llama-tray/
├── assets/
│   └── llama.ico          # 默认托盘图标
├── scripts/
│   ├── create-desktop-shortcut.ps1  # 一键创建桌面快捷方式
│   └── toggle-autostart.ps1         # 切换开机自启动
├── llama-tray.ps1         # 托盘主程序（PowerShell）
├── start-tray.vbs         # 静默后台启动器
├── start-tray.cmd         # 双击启动脚本
├── config.example.json    # 配置模板
├── config.json            # 运行时配置文件
├── LICENSE                # MIT 许可证
└── README.md
```

---

## 📄 License

Distributed under the **MIT License**. See [LICENSE](LICENSE) for more information.
