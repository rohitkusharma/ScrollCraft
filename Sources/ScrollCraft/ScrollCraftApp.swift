import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }
}

@main
struct ScrollCraftApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var coordinator = AppCoordinator()

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(coordinator: coordinator, settings: coordinator.settings)
        } label: {
            Image(systemName: menuBarSymbolName)
                .accessibilityLabel("ScrollCraft")
        }
        .menuBarExtraStyle(.window)
    }

    private var menuBarSymbolName: String {
        if !coordinator.isAccessibilityGranted || !coordinator.isTapRunning {
            return "exclamationmark.triangle"
        }
        return coordinator.settings.isEnabled
            ? "arrow.up.and.down.circle.fill"
            : "arrow.up.and.down.circle"
    }
}
