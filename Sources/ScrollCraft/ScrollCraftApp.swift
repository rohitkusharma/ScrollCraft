// File: ScrollCraftApp.swift (Module: ScrollCraft)
// Application entry point configuring accessory (menu-bar-only) lifecycle and MenuBarExtra UI.

import AppKit
import SwiftUI

/// AppKit delegate that keeps ScrollCraft hidden from the Dock and Command-Tab switcher.
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Configures `.accessory` activation policy right after launch.
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }
}

/// SwiftUI `@main` application hosting the persistent menu bar popover window.
@main
struct ScrollCraftApp: App {
    /// Bridge AppKit lifecycle callbacks into `AppDelegate`.
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    /// Long-lived coordinator managing permissions, HID devices, settings, and scroll engine.
    @StateObject private var coordinator = AppCoordinator()

    var body: some Scene {
        // Render the menu bar icon and open `MenuBarView` inside a popover window on click.
        MenuBarExtra {
            MenuBarView(coordinator: coordinator, settings: coordinator.settings)
        } label: {
            Image(nsImage: menuBarImage)
                .accessibilityLabel("ScrollCraft")
        }
        .menuBarExtraStyle(.window)
    }

    /// Computes the solid monochrome circle glyph reflecting active vs paused state.
    private var menuBarImage: NSImage {
        let hasIssue = !coordinator.isAccessibilityGranted || !coordinator.isTapRunning
        return ScrollCraftLogo.menuBarImage(
            isEnabled: coordinator.settings.isEnabled,
            hasIssue: hasIssue
        )
    }
}
