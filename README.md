# AutoScroll for macOS

Windows-style middle-click auto-scroll utility for macOS, built with Swift, AppKit, SwiftUI, and CoreGraphics.

## Features

- **Smart Dual Trigger**:
  - **Quick middle-click** toggles sticky auto-scroll mode (move pointer away from the anchor to scroll; click any mouse button or press `Esc` to stop).
  - **Hold & drag** (or hold past 220 ms) scrolls while held and stops immediately on release.
  - Configurable to **Smart (Both)**, **Click to Toggle Only**, or **Hold to Scroll Only**.
- **Distance-Based Progressive Speed**: Scrolling starts gentle just outside the deadzone and accelerates smoothly the farther you move the pointer from the anchor.
- **Omnidirectional**: Supports both vertical and horizontal scrolling with a soft per-axis deadzone (plus a Vertical-Only option).
- **Floating Origin Reticle**: Non-activating translucent circle at the anchor point with directional indicators and adjustable size (`20–60 px`).
- **Smart Link & Tab Passthrough**: Uses macOS Accessibility to let quick middle-clicks on links (`AXLink`) and browser tabs (`AXTab`) pass through so opening links in new tabs or closing tabs keeps working naturally.
- **App Exclusions**: Per-app exclusion list (e.g., Blender, Fusion 360) plus one-click exclusion of your last active app from the menu bar popover.
- **Menu Bar Utility**: Runs cleanly in the menu bar (`LSUIElement`) with speed, deadzone, reticle size, acceleration curve, direction reversal, and launch-at-login controls.

## Build & Package

```bash
# Run unit tests
swift test --disable-sandbox

# Build release AutoScroll.app bundle into ./dist/AutoScroll.app
./scripts/build_app.sh

# Package AutoScroll-<version>.dmg into ./dist/
./scripts/build_dmg.sh
```

## First Launch & Permissions

1. Open `dist/AutoScroll.app` (or move `AutoScroll.app` into `/Applications` first).
2. Click the AutoScroll icon in the macOS menu bar and choose **Grant Permission & Open Settings**.
3. Enable **AutoScroll** in **System Settings → Privacy & Security → Accessibility**.
4. AutoScroll automatically activates as soon as Accessibility permission is granted.
