// File: AppCoordinator.swift (Module: ScrollCraft)
// Main-actor coordinator wiring ScrollCraftSettings, HIDDeviceTracker, ReticleWindowController,
// ScrollEngine, Accessibility polling, installed app discovery, and active-app tracking together.

import AppKit
import Combine
import Foundation
import ScrollCraftCore

/// Top-level navigation tabs inside the menu bar popover.
public enum MenuBarTab: String, CaseIterable, Sendable {
    case devices = "devices"
    case autoScroll = "autoScroll"

    /// Segment display label shown at the top of `MenuBarView`.
    public var title: String {
        switch self {
        case .devices: return "Scroll Devices"
        case .autoScroll: return "Auto-Scroll"
        }
    }
}

/// Orchestrates app runtime state, permissions, device list selection, exclusions, and engine callbacks.
@MainActor
public final class AppCoordinator: ObservableObject {
    /// Observable persisted preferences and device profiles.
    public let settings: ScrollCraftSettings
    /// Non-activating reticle HUD controller displayed during active auto-scroll.
    private let reticleController: ReticleWindowController
    /// IOKit HID monitor identifying trackpad vs mouse hardware.
    private let hidTracker: HIDDeviceTracker
    /// CoreGraphics event tap and scrolling synthesis engine.
    private let engine: ScrollEngine

    @Published public private(set) var isAccessibilityGranted: Bool
    @Published public private(set) var isTapRunning: Bool = false
    @Published public private(set) var isScrollingActive: Bool = false
    @Published public private(set) var lastExternalAppName: String?
    @Published public private(set) var lastExternalBundleID: String?
    @Published public var newBundleIDInput: String = ""
    @Published public var showExclusionsSection: Bool = false
    @Published public private(set) var installedApps: [InstalledApp] = []
    @Published public private(set) var connectedDevices: [InputDeviceInfo] = []
    @Published public var selectedDeviceID: String = DeviceScrollProfile.defaultTrackpadFallback().id
    @Published public var selectedTab: MenuBarTab = .devices

    private var permissionPollTask: Task<Void, Never>?
    private var workspaceTask: Task<Void, Never>?
    private var installedAppsTask: Task<Void, Never>?

    /// Initializes core subsystems, registers callbacks, and starts Accessibility/workspace observers.
    public init() {
        let settings = ScrollCraftSettings()
        let reticle = ReticleWindowController(reticleSize: settings.reticleSize)
        let hidTracker = HIDDeviceTracker(initiallyVerifiedMouseIDs: Set(settings.verifiedMouseIDs))
        self.settings = settings
        self.reticleController = reticle
        self.hidTracker = hidTracker
        self.isAccessibilityGranted = AccessibilityInspector.isTrusted(promptIfNeeded: false)

        // Bridge background engine lifecycle events back onto the MainActor UI and HUD.
        weak var weakSelf: AppCoordinator?
        let callbacks = EngineCallbacks(
            onActivated: { anchor, verticalOnly in
                weakSelf?.isScrollingActive = true
                reticle.show(atQuartzPoint: anchor, verticalOnly: verticalOnly)
            },
            onDirectionChanged: { direction, verticalOnly in
                reticle.updateDirection(direction, verticalOnly: verticalOnly)
            },
            onDeactivated: {
                weakSelf?.isScrollingActive = false
                reticle.hide()
            },
            onTapStatusChanged: { running in
                weakSelf?.isTapRunning = running
            }
        )

        self.engine = ScrollEngine(
            config: settings.engineConfig,
            callbacks: callbacks,
            hidTracker: hidTracker
        )
        weakSelf = self

        // Observe connected pointing devices and persist mouse verification from real pointer input.
        hidTracker.onDevicesChanged = { [weak self] devices in
            self?.handleConnectedDevicesChanged(devices)
        }
        hidTracker.onMouseVerified = { [weak self] verifiedID in
            guard let self else { return }
            if !self.settings.verifiedMouseIDs.contains(verifiedID) {
                self.settings.verifiedMouseIDs.append(verifiedID)
            }
        }
        hidTracker.start()

        // Push settings mutations immediately to both the reticle window and scroll engine.
        settings.onConfigChanged = { [weak self] newConfig in
            self?.reticleController.updateSize(newConfig.reticleSize)
            self?.engine.updateConfig(newConfig)
        }

        // Seed the last external foreground application so quick-exclusion works right away.
        if let frontApp = NSWorkspace.shared.frontmostApplication,
           frontApp.bundleIdentifier != Bundle.main.bundleIdentifier {
            lastExternalAppName = frontApp.localizedName
            lastExternalBundleID = frontApp.bundleIdentifier
            engine.updateFrontmostBundleID(frontApp.bundleIdentifier)
        }

        // Watch app activation notifications to keep exclusions and quick-exclude button current.
        workspaceTask = Task { [weak self] in
            let notifications = NSWorkspace.shared.notificationCenter.notifications(
                named: NSWorkspace.didActivateApplicationNotification
            )
            for await notification in notifications {
                guard let self else { return }
                guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                    continue
                }
                let bundleID = app.bundleIdentifier
                let name = app.localizedName
                self.engine.updateFrontmostBundleID(bundleID)
                if bundleID != Bundle.main.bundleIdentifier {
                    self.lastExternalBundleID = bundleID
                    self.lastExternalAppName = name
                }
            }
        }

        startIfPermittedOrPoll()
        refreshInstalledApps()
    }

    deinit {
        permissionPollTask?.cancel()
        workspaceTask?.cancel()
        installedAppsTask?.cancel()
        hidTracker.stop()
    }

    /// Prompts for Accessibility permission (or opens System Settings) and polls until granted.
    public func requestAccessibilityPermission() {
        let trusted = AccessibilityInspector.isTrusted(promptIfNeeded: true)
        isAccessibilityGranted = trusted
        if trusted {
            _ = engine.start()
        } else {
            AccessibilityInspector.openAccessibilitySettings()
            startPermissionPolling()
        }
    }

    /// Re-checks Accessibility trust and macOS global Natural Scrolling state when popover opens.
    public func refreshPermissionStates() {
        isAccessibilityGranted = AccessibilityInspector.isTrusted(promptIfNeeded: false)
        settings.refreshSystemNaturalScrolling()
    }

    /// Returns all visible connected devices, disconnected saved profiles, and fallback profiles for the picker.
    public func selectableDeviceProfiles() -> [DeviceScrollProfile] {
        let ignored = Set(settings.ignoredDeviceIDs)
        var list: [DeviceScrollProfile] = connectedDevices
            .filter { !ignored.contains($0.id) }
            .map { settings.profile(for: $0) }
        let existingIDs = Set(list.map(\.id))

        for saved in settings.deviceProfiles.values.sorted(by: { $0.deviceName < $1.deviceName }) {
            if !ignored.contains(saved.id) && !existingIDs.contains(saved.id) {
                list.append(saved)
            }
        }

        list.append(settings.trackpadFallbackProfile)
        list.append(settings.mouseFallbackProfile)
        return list
    }

    /// Hides a non-trackpad external device ID (e.g. an unwanted receiver) from the device selector.
    public func hideDevice(id: String) {
        guard id != "builtin:trackpad", !id.hasPrefix("fallback:") else { return }
        if !settings.ignoredDeviceIDs.contains(id) {
            settings.ignoredDeviceIDs.append(id)
        }
        let available = selectableDeviceProfiles()
        if let first = available.first {
            selectedDeviceID = first.id
        }
    }

    /// Clears hidden device filters so all detected devices appear in the picker again.
    public func restoreHiddenDevices() {
        settings.ignoredDeviceIDs = []
        handleConnectedDevicesChanged(connectedDevices)
    }

    /// Resolves the `DeviceScrollProfile` currently selected in the Scroll Devices card.
    public func currentSelectedProfile() -> DeviceScrollProfile {
        let all = selectableDeviceProfiles()
        if let match = all.first(where: { $0.id == selectedDeviceID }) {
            return match
        }
        return all.first ?? settings.trackpadFallbackProfile
    }

    /// Formats a status subtitle (`Kind · Transport` or fallback/disconnected description) for the active device card.
    public func deviceSubtitle(for profile: DeviceScrollProfile) -> String {
        if profile.id == DeviceScrollProfile.defaultTrackpadFallback().id ||
            profile.id == DeviceScrollProfile.defaultMouseFallback().id {
            return "Fallback rule when device is unrecognized"
        }
        if let info = connectedDevices.first(where: { $0.id == profile.id }) {
            return "\(info.kind.displayName) · \(info.transport)"
        }
        return "\(profile.kind.displayName) · Disconnected"
    }

    /// Toggles exclusion of the most recently active non-ScrollCraft application.
    public func toggleLastExternalAppExclusion() {
        guard let bundleID = lastExternalBundleID else { return }
        toggleExcludedBundleID(bundleID)
    }

    /// Adds a trimmed bundle identifier to the excluded-apps list if not already present.
    public func addExcludedBundleID(_ bundleID: String) {
        let trimmed = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !settings.excludedBundleIDs.contains(trimmed) else { return }
        settings.excludedBundleIDs.append(trimmed)
    }

    /// Toggles presence of `bundleID` in `excludedBundleIDs`.
    public func toggleExcludedBundleID(_ bundleID: String) {
        if let idx = settings.excludedBundleIDs.firstIndex(of: bundleID) {
            settings.excludedBundleIDs.remove(at: idx)
        } else {
            addExcludedBundleID(bundleID)
        }
    }

    /// Removes `bundleID` from `excludedBundleIDs`.
    public func removeExcludedBundleID(_ bundleID: String) {
        settings.excludedBundleIDs.removeAll { $0 == bundleID }
    }

    /// Looks up the display name for an excluded bundle ID.
    public func excludedAppDisplayName(for bundleID: String) -> String? {
        InstalledAppDiscovery.displayName(forBundleID: bundleID, installedApps: installedApps)
    }

    /// Asynchronously scans `/Applications` and `~/Applications` to populate the app picker menu.
    public func refreshInstalledApps() {
        installedAppsTask?.cancel()
        let currentBundleID = Bundle.main.bundleIdentifier
        installedAppsTask = Task { [weak self] in
            let apps = await Task.detached(priority: .utility) {
                InstalledAppDiscovery.discoverApps(excludingBundleID: currentBundleID)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.installedApps = apps
        }
    }

    /// Updates `connectedDevices` and keeps `selectedDeviceID` pointing at a valid visible device.
    private func handleConnectedDevicesChanged(_ devices: [InputDeviceInfo]) {
        connectedDevices = devices
        let availableIDs = Set(selectableDeviceProfiles().map(\.id))
        if !availableIDs.contains(selectedDeviceID) ||
            selectedDeviceID.hasPrefix("fallback:") {
            if let first = devices.first {
                selectedDeviceID = first.id
            }
        }
    }

    /// Starts the CoreGraphics event tap immediately if trusted, or begins 1-second permission polling.
    private func startIfPermittedOrPoll() {
        isAccessibilityGranted = AccessibilityInspector.isTrusted(promptIfNeeded: false)
        if isAccessibilityGranted {
            _ = engine.start()
        } else {
            startPermissionPolling()
        }
    }

    /// Polls Accessibility trust every second until granted, then starts `ScrollEngine` and exits.
    private func startPermissionPolling() {
        permissionPollTask?.cancel()
        permissionPollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                let trusted = AccessibilityInspector.isTrusted(promptIfNeeded: false)
                self.isAccessibilityGranted = trusted
                if trusted {
                    _ = self.engine.start()
                    return
                }
            }
        }
    }
}
