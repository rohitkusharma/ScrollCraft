# ScrollCraft for macOS

Per-device scrolling control and Windows-style middle-click auto-scroll utility for macOS, plus a cross-platform **Chromium browser extension** (Windows, Linux, macOS, ChromeOS). Built with Swift, AppKit, SwiftUI, CoreGraphics, IOKit HID, and Manifest V3 JavaScript.

- **Deployment / Download Page:** https://rohitkusharma.github.io/ScrollCraft/
- **GitHub Releases:** https://github.com/rohitkusharma/ScrollCraft/releases
- **Chromium Extension Source:** [`extension/`](extension/)
- **Privacy Policy:** https://rohitkusharma.github.io/ScrollCraft/privacy.html

## Features

### Per-Device Scrolling
- **Independent Natural Scrolling (Vertical & Horizontal)**: Enable Natural scrolling on your Trackpad while keeping Classic scrolling on your Mouse (or vice versa), with `System` / `Natural` / `Classic` modes per device that stay accurate regardless of macOS global settings.
- **Chromium Browser Swipe Toggle**: Switch trackpad 2-finger swipe navigation between **2-finger drag left → Back / right → Forward** and **left → Forward / right → Back** in Chromium-based browsers (Brave, Chrome, Edge) while keeping horizontal scrolling Natural.
- **Individual HID Device Profiles**: Discovers connected mice and trackpads (automatically filtering out keyboard-only 2.4G/combo receivers until real mouse input is detected, plus a Hide/Show option) with persistent per-device profiles and automatic fallback rules.
- **Per-Device Scroll Speed**: Tune scroll sensitivity (`0.25x–4.0x`) per device.
- **Smooth Wheel Scrolling**: Optional 120 Hz pixel interpolation for discrete notched mouse wheels.

### Middle-Click Auto-Scroll
- **Smart Dual Trigger**:
  - **Quick middle-click** toggles sticky auto-scroll mode (move pointer away from the anchor to scroll; click any mouse button or press `Esc` to stop).
  - **3-finger trackpad tap** toggles sticky auto-scroll directly on your MacBook/Magic Trackpad.
  - **Hold & drag** (or hold past 220 ms) scrolls while held and stops immediately on release.
  - Configurable to **Smart (Both)**, **Click to Toggle Only**, or **Hold to Scroll Only**.
- **Distance-Based Progressive Speed**: Scrolling starts gentle just outside the deadzone and accelerates smoothly the farther you move the pointer from the anchor.
- **Omnidirectional**: Supports both vertical and horizontal scrolling with a soft per-axis deadzone (plus a Vertical-Only option).
- **Floating Origin Reticle**: Non-activating translucent circle at the anchor point with directional indicators and adjustable size (`20–60 px`).
- **Smart Link & Tab Passthrough**: Uses macOS Accessibility to let quick middle-clicks on links (`AXLink`) and browser tabs (`AXTab`) pass through so opening links in new tabs or closing tabs keeps working naturally.
- **App Exclusions**: Per-app exclusion list (e.g., Blender, Fusion 360), a system app picker, and one-click exclusion of your last active app from the menu bar popover.

## Build & Package

```bash
# Run unit tests
swift test --disable-sandbox -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing

# Build release ScrollCraft.app bundle into ./dist/ScrollCraft.app
# Automatically signs with local Keychain cert "ScrollCraft Local" if present, else ad-hoc "-"
./scripts/build_app.sh

# Optionally override signing identity (e.g., ad-hoc for public distribution)
CODESIGN_IDENTITY="-" ./scripts/build_dmg.sh

# Test and package the Chromium extension into ./dist/ScrollCraft-Chromium-<version>.zip
./scripts/build_extension.sh
```

> **Tip for local builders:** Creating a self-signed **Code Signing** certificate named `ScrollCraft Local` in **Keychain Access** (`Always Trust` for Code Signing) allows [build_app.sh](scripts/build_app.sh) to sign with a stable certificate identity so macOS preserves Accessibility permissions across your own local rebuilds.

## Chromium Extension (Windows / Linux / macOS / ChromeOS)

Users without a Mac can use ScrollCraft inside **Chrome, Brave, Edge, Arc, or Vivaldi** via [`extension/`](extension/):

- **Middle-Click, Shortcut & Popup Auto-Scroll**: Click-to-toggle or hold-to-scroll on any webpage or nested scrollable container (independent vertical & horizontal scroll chaining), toggle from the popup (**Toggle Now**) or with `Alt+S` (`Option+S` on macOS, customizable at `chrome://extensions/shortcuts`), smart link/input passthrough, Shadow DOM floating reticle (`20–60 px`), and `Esc` cancellation.
- **Heuristic Trackpad vs. Mouse Wheel Rules**: Automatically distinguishes continuous trackpad gestures from discrete/zoomed mouse wheels (`50+ Hz` / dual-axis cadence vs discrete notches) to apply separate vertical/horizontal inversion, speed (`0.25x–4.0x`), and optional smooth mouse scrolling while preserving native 2-finger Back/Forward history swipes.
- **Per-Site Exclusions**: Exclude domains in one click from the popup or add domain/wildcard rules (`*.example.com`).
- **Browser Scope Note**: Web extensions operate on DOM/layout scrolling and scrollable containers; Chromium restricts `VisualViewport` pinch-zoom panning and browser-level 2-finger history swipe gestures from extension scripts. For OS-level trackpad/mouse inversion everywhere (including pinch-zoom and browser swipe reversal), use the native macOS `ScrollCraft.app`.

### Install Extension Locally (Load Unpacked)
1. Download `ScrollCraft-Chromium-2.3.0.zip` from [GitHub Releases](https://github.com/rohitkusharma/ScrollCraft/releases) and unzip it (or clone the repo and use [`extension/`](extension/)).
2. Open `chrome://extensions` (or `brave://extensions` / `edge://extensions`).
3. Enable **Developer mode** in the top-right corner.
4. Click **Load unpacked** and select the extracted extension folder (or [`extension/`](extension/)).

## First Launch & Permissions

1. Download the latest `ScrollCraft-<version>.dmg` from the [GitHub Releases](https://github.com/rohitkusharma/ScrollCraft/releases) page (or build `dist/ScrollCraft.app`) and drag `ScrollCraft.app` into `/Applications`.
2. If macOS Gatekeeper flags the un-notarized download on first launch, open **System Settings → Privacy & Security → Open Anyway**, or run:
   ```bash
   xattr -cr /Applications/ScrollCraft.app
   ```
3. Launch **ScrollCraft**, click the circular ScrollCraft icon in the macOS menu bar, and choose **Grant Permission & Open Settings**.
4. Enable **ScrollCraft** in **System Settings → Privacy & Security → Accessibility**.
5. ScrollCraft activates automatically as soon as Accessibility permission is granted.
