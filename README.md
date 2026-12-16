<div align="center">

# ProtsApp 1.0

**Native Apple Silicon WhatsApp Desktop for macOS**  
*Built with Swift, SwiftUI, AppKit, WebKit, Metal, MPS, Vision, CryptoKit, LocalAuthentication & SQLite3 — Zero Electron, Zero External Dependencies.*

[![macOS](https://img.shields.io/badge/macOS-14.0%2B-blueviolet?style=for-the-badge&logo=apple)](https://www.apple.com/macos/)
[![Architecture](https://img.shields.io/badge/Apple%20Silicon-ARM64-9333EA?style=for-the-badge&logo=apple)](https://developer.apple.com/silicon/)
[![Swift](https://img.shields.io/badge/Swift-5.10%2B-F05138?style=for-the-badge&logo=swift)](https://swift.org)
[![Tests](https://img.shields.io/badge/Tests-42%2F42%20Passing-25D366?style=for-the-badge)](#build--test)
[![License](https://img.shields.io/badge/License-Apache%202.0-blue?style=for-the-badge)](LICENSE)

</div>

---

> [!WARNING]
> **Important Disclaimer — Features May Be Unpredictable**  
> All features in ProtsApp 1.0 are unit-tested (42/42 passing), **but real-world behavior may be unpredictable**, especially when WhatsApp Web updates its DOM or macOS permissions change. If you spot a bug, crash, or broken feature, please **[open a GitHub Issue](../../issues/new)**!

> [!NOTE]
> **About the `"ProtsApp WebCrypto Master Key"` Keychain Prompt**  
> **ProtsApp is NOT a crypto miner.**  
> When you first launch ProtsApp, macOS may show:  
> *"ProtsApp wants to use your confidential information stored in 'ProtsApp WebCrypto Master Key' in your keychain."*  
> This is **Apple WebKit's built-in Web Crypto API (`window.crypto.subtle`)** key used by **WhatsApp Web for end-to-end encryption (E2EE)** of your chats. Click **Always Allow** so WhatsApp Web can encrypt and decrypt your messages normally. This entire project is **100% open source** with zero external dependencies—feel free to audit every line in [`Sources/ProtsApp/`](Sources/ProtsApp).

---

## Highlights

| Category | Features |
|---|---|
| **Native Shell & Controls** | Pure SwiftUI + AppKit + `WKWebView` (zero Electron/Catalyst), custom **Amethyst Crystal** faceted window controls, Menu Bar status icon (`P (N)`), live Dock unread badge, native `UNUserNotificationCenter` notifications with inline **Quick Reply**. |
| **ProtsApp Switch** | Instant in-app session switching (`Cmd + Shift + N`): **Standard**, **Ephemeral (RAM-Only)**, and Touch ID **Encrypted Vault** (`CryptoKit` AES-GCM) with **Panic Wipe** (`Cmd + Shift + W`) & screen-share protection. |
| **On-Device AI & Translation** | 100% local `FoundationModels` chat summarizer + 3 contextual reply drafts (**Casual**, **Friendly**, **Professional** — never auto-sent), on-device Apple `Translation` (`Cmd + Shift + L`), and Apple **Vision OCR** (`Cmd + Y`). |
| **Hardware Acceleration** | Apple Silicon **Metal Performance Shaders (MPS)** image resizing & EXIF stripping on upload, zero-idle-draw `MTKView` overlays, SQLite3 WAL mode with write coalescing, and adaptive **CapabilityManager** (Tiers 1–4 across macOS 14–27). |
| **Power-User QoL** | **Quick Chat Switcher** (`Cmd + K`), **Unread Filter** (`Cmd + U`), **Chat 1–9** (`Cmd + 1..9`), **Always-on-Top** (`Cmd + Shift + P`), **Privacy Blur Hover Shield** (`Cmd + B`), **5 Curated CSS Themes** (`Cmd + T`), **Scheduled Messages** (`Cmd + Shift + M`), **Offline Outbox Queue**, **Encrypted `.protsvault` Chat Exporter** (`Cmd + E`), **VIP Contact CRM** (`Cmd + Option + N`), **Slash Snippets**, and **Voice-Note Speed Controls** (`1.0x–2.5x`). |

---

## Keyboard Shortcuts

| Shortcut | Action |
|---|---|
| `Cmd + K` | Quick Chat Switcher |
| `Cmd + U` | Toggle Unread Chats Filter |
| `Cmd + 1..9` | Jump to Chat 1–9 |
| `Cmd + Shift + N` | **ProtsApp Switch** (Standard / Ephemeral / Encrypted Vault) |
| `Cmd + Shift + W` | **Panic Wipe** Ephemeral Session & Clipboard |
| `Cmd + L` | Lock ProtsApp (Touch ID / Password) |
| `Cmd + B` | Toggle Privacy Blur Hover Shield |
| `Cmd + T` | Cycle Custom Theme (`Default`, `OLED Black`, `Amethyst Cavern`, `Nord`, `Catppuccin`) |
| `Cmd + Shift + S` | Summarize Current Chat (On-Device AI) |
| `Cmd + Shift + L` | Translate Selected / Latest Message (On-Device) |
| `Cmd + Shift + M` | Schedule Message |
| `Cmd + Y` | Media Lightbox & Vision OCR |
| `Cmd + E` | Export Active Chat (`.md` / `.html` / `.protsvault`) |
| `Cmd + Option + N` | Private Contact CRM & VIP Drawer |
| `Cmd + Shift + P` | Toggle Always-on-Top Floating Window |
| `Cmd + R` / `Cmd + Option + R` | Reload / Hard Reload from Origin |
| `Cmd + Shift + I` | Toggle Web Inspector (`WKWebView.isInspectable`) |

---

## Install

### Option 1: Download DMG (Recommended)
1. Download **`ProtsApp-1.0.dmg`** from the [Releases](../../releases) page.
2. Open the `.dmg` and drag **ProtsApp** into **Applications**.
3. Launch **ProtsApp** and click **Always Allow** on the WebKit `ProtsApp WebCrypto Master Key` Keychain prompt.

### Option 2: Build from Source (Terminal-Only, No Xcode GUI)
```bash
git clone https://github.com/mylinuxmailbox-code/ProtsApp.git
cd ProtsApp
swift build -c release
swift test -c release
chmod +x build.sh
./build.sh
open ProtsApp.app
```

---

## Signing & Permissions

`build.sh` auto-detects a local code-signing identity (`CODESIGN_IDENTITY`, `"ProtsApp Local Dev"`, `Developer ID Application`, or `Apple Development`) and falls back to ad-hoc signing (`-`) for local development. For persistent Keychain & TCC permissions across rebuilds, create a self-signed Code Signing certificate named `ProtsApp Local Dev` in **Keychain Access** before running `./build.sh`.

---

## License

Licensed under the **Apache License 2.0**. See [LICENSE](LICENSE) for details.
