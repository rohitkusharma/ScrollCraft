import AppKit
import Combine
import Foundation
import ScrollCraftCore

public enum MenuBarTab: String, CaseIterable, Sendable {
    case devices = "devices"
    case autoScroll = "autoScroll"

    public var title: String {
        switch self {
        case .devices: return "Scroll Devices"
        case .autoScroll: return "Auto-Scroll"
        }
    }
}

@MainActor
public final class AppCoordinator: ObservableObject {
    public let settings: ScrollCraftSettings
    private let reticleController: ReticleWindowController
    private let hidTracker: HIDDeviceTracker
    private let engine: ScrollEngine

    @Published public private(set) var isAccessibilityGranted: Bool
    @Published public private(set) var isInputMonitoringGranted: Bool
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

    public init() {
        let settings = ScrollCraftSettings()
        let reticle = ReticleWindowController(reticleSize: settings.reticleSize)
        let hidTracker = HIDDeviceTracker(initiallyVerifiedMouseIDs: Set(settings.verifiedMouseIDs))
        self.settings = settings
        self.reticleController = reticle
        self.hidTracker = hidTracker
        self.isAccessibilityGranted = AccessibilityInspector.isTrusted(promptIfNeeded: false)
        self.isInputMonitoringGranted = AccessibilityInspector.isInputMonitoringGranted()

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

        settings.onConfigChanged = { [weak self] newConfig in
            self?.reticleController.updateSize(newConfig.reticleSize)
            self?.engine.updateConfig(newConfig)
        }

        if let frontApp = NSWorkspace.shared.frontmostApplication,
           frontApp.bundleIdentifier != Bundle.main.bundleIdentifier {
            lastExternalAppName = frontApp.localizedName
            lastExternalBundleID = frontApp.bundleIdentifier
            engine.updateFrontmostBundleID(frontApp.bundleIdentifier)
        }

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

    public func requestInputMonitoringPermission() {
        let granted = AccessibilityInspector.requestInputMonitoringPermission()
        isInputMonitoringGranted = granted
        if !granted {
            AccessibilityInspector.openInputMonitoringSettings()
            startPermissionPolling()
        }
    }

    public func refreshPermissionStates() {
        isAccessibilityGranted = AccessibilityInspector.isTrusted(promptIfNeeded: false)
        isInputMonitoringGranted = AccessibilityInspector.isInputMonitoringGranted()
        settings.refreshSystemNaturalScrolling()
    }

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

    public func restoreHiddenDevices() {
        settings.ignoredDeviceIDs = []
        handleConnectedDevicesChanged(connectedDevices)
    }

    public func currentSelectedProfile() -> DeviceScrollProfile {
        let all = selectableDeviceProfiles()
        if let match = all.first(where: { $0.id == selectedDeviceID }) {
            return match
        }
        return all.first ?? settings.trackpadFallbackProfile
    }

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

    public func toggleLastExternalAppExclusion() {
        guard let bundleID = lastExternalBundleID else { return }
        toggleExcludedBundleID(bundleID)
    }

    public func addExcludedBundleID(_ bundleID: String) {
        let trimmed = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !settings.excludedBundleIDs.contains(trimmed) else { return }
        settings.excludedBundleIDs.append(trimmed)
    }

    public func toggleExcludedBundleID(_ bundleID: String) {
        if let idx = settings.excludedBundleIDs.firstIndex(of: bundleID) {
            settings.excludedBundleIDs.remove(at: idx)
        } else {
            addExcludedBundleID(bundleID)
        }
    }

    public func removeExcludedBundleID(_ bundleID: String) {
        settings.excludedBundleIDs.removeAll { $0 == bundleID }
    }

    public func excludedAppDisplayName(for bundleID: String) -> String? {
        InstalledAppDiscovery.displayName(forBundleID: bundleID, installedApps: installedApps)
    }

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

    private func startIfPermittedOrPoll() {
        isAccessibilityGranted = AccessibilityInspector.isTrusted(promptIfNeeded: false)
        isInputMonitoringGranted = AccessibilityInspector.isInputMonitoringGranted()
        if isAccessibilityGranted {
            _ = engine.start()
        }
        if !isAccessibilityGranted || !isInputMonitoringGranted {
            startPermissionPolling()
        }
    }

    private func startPermissionPolling() {
        permissionPollTask?.cancel()
        permissionPollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                let trusted = AccessibilityInspector.isTrusted(promptIfNeeded: false)
                let inputGranted = AccessibilityInspector.isInputMonitoringGranted()
                self.isAccessibilityGranted = trusted
                self.isInputMonitoringGranted = inputGranted
                if trusted {
                    _ = self.engine.start()
                }
                if trusted && inputGranted {
                    return
                }
            }
        }
    }
}
