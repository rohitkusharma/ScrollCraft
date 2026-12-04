// File: Settings.swift (Module: ScrollCraftCore)
// Defines configuration models (`TriggerMode`, `ScrollAxes`, `EngineConfig`) and `ScrollCraftSettings`,
// which persists user preferences in `UserDefaults`, manages Launch at Login, and observes macOS
// Natural Scrolling changes.

import Foundation
import ServiceManagement

/// Controls how middle mouse clicks initiate or sustain auto-scroll mode.
public enum TriggerMode: String, CaseIterable, Codable, Sendable {
    case both = "both"
    case toggleOnly = "toggleOnly"
    case holdOnly = "holdOnly"

    /// Human-readable option name shown in the Trigger Mode menu.
    public var displayName: String {
        switch self {
        case .both: return "Smart (Click Toggle + Hold)"
        case .toggleOnly: return "Click to Toggle Only"
        case .holdOnly: return "Hold to Scroll Only"
        }
    }
}

/// Constrains auto-scroll panning to both axes or vertical only.
public enum ScrollAxes: String, CaseIterable, Codable, Sendable {
    case omnidirectional = "omnidirectional"
    case verticalOnly = "verticalOnly"

    /// Human-readable label shown in the Scroll Axes segmented picker.
    public var displayName: String {
        switch self {
        case .omnidirectional: return "Vertical & Horizontal"
        case .verticalOnly: return "Vertical Only"
        }
    }
}

/// Immutable thread-safe snapshot of all runtime settings read by `ScrollEngine`.
public struct EngineConfig: Sendable, Equatable {
    public var isEnabled: Bool
    public var autoScrollEnabled: Bool
    public var perDeviceScrollEnabled: Bool
    public var systemNaturalScrolling: Bool
    public var triggerMode: TriggerMode
    public var scrollAxes: ScrollAxes
    public var deadzoneRadius: Double
    public var speedMultiplier: Double
    public var accelerationExponent: Double
    public var reverseDirection: Bool
    public var smartPassthrough: Bool
    public var threeFingerTapAutoScroll: Bool
    public var showReticle: Bool
    public var reticleSize: Double
    public var holdThresholdMs: Double
    public var excludedBundleIDs: Set<String>
    public var deviceProfiles: [String: DeviceScrollProfile]
    public var trackpadFallbackProfile: DeviceScrollProfile
    public var mouseFallbackProfile: DeviceScrollProfile

    public init(
        isEnabled: Bool = true,
        autoScrollEnabled: Bool = true,
        perDeviceScrollEnabled: Bool = true,
        systemNaturalScrolling: Bool = true,
        triggerMode: TriggerMode = .both,
        scrollAxes: ScrollAxes = .omnidirectional,
        deadzoneRadius: Double = 14.0,
        speedMultiplier: Double = 1.0,
        accelerationExponent: Double = 1.65,
        reverseDirection: Bool = false,
        smartPassthrough: Bool = true,
        threeFingerTapAutoScroll: Bool = true,
        showReticle: Bool = true,
        reticleSize: Double = 30.0,
        holdThresholdMs: Double = 220.0,
        excludedBundleIDs: Set<String> = [],
        deviceProfiles: [String: DeviceScrollProfile] = [:],
        trackpadFallbackProfile: DeviceScrollProfile = .defaultTrackpadFallback(),
        mouseFallbackProfile: DeviceScrollProfile = .defaultMouseFallback()
    ) {
        self.isEnabled = isEnabled
        self.autoScrollEnabled = autoScrollEnabled
        self.perDeviceScrollEnabled = perDeviceScrollEnabled
        self.systemNaturalScrolling = systemNaturalScrolling
        self.triggerMode = triggerMode
        self.scrollAxes = scrollAxes
        self.deadzoneRadius = deadzoneRadius
        self.speedMultiplier = speedMultiplier
        self.accelerationExponent = accelerationExponent
        self.reverseDirection = reverseDirection
        self.smartPassthrough = smartPassthrough
        self.threeFingerTapAutoScroll = threeFingerTapAutoScroll
        self.showReticle = showReticle
        self.reticleSize = reticleSize
        self.holdThresholdMs = holdThresholdMs
        self.excludedBundleIDs = excludedBundleIDs
        self.deviceProfiles = deviceProfiles
        self.trackpadFallbackProfile = trackpadFallbackProfile
        self.mouseFallbackProfile = mouseFallbackProfile
    }
}

/// Main-actor observable store backing ScrollCraft preferences, per-device rules, and Login Item status.
@MainActor
public final class ScrollCraftSettings: ObservableObject {
    /// Centralized `UserDefaults` storage keys.
    private enum Keys {
        static let isEnabled = "isEnabled"
        static let autoScrollEnabled = "autoScrollEnabled"
        static let perDeviceScrollEnabled = "perDeviceScrollEnabled"
        static let triggerMode = "triggerMode"
        static let scrollAxes = "scrollAxes"
        static let deadzoneRadius = "deadzoneRadius"
        static let speedMultiplier = "speedMultiplier"
        static let accelerationExponent = "accelerationExponent"
        static let reverseDirection = "reverseDirection"
        static let smartPassthrough = "smartPassthrough"
        static let threeFingerTapAutoScroll = "threeFingerTapAutoScroll"
        static let showReticle = "showReticle"
        static let reticleSize = "reticleSize"
        static let holdThresholdMs = "holdThresholdMs"
        static let excludedBundleIDs = "excludedBundleIDs"
        static let deviceProfiles = "deviceProfiles"
        static let trackpadFallbackProfile = "trackpadFallbackProfile"
        static let mouseFallbackProfile = "mouseFallbackProfile"
        static let verifiedMouseIDs = "verifiedMouseIDs"
        static let ignoredDeviceIDs = "ignoredDeviceIDs"
    }

    private let defaults: UserDefaults
    nonisolated(unsafe) private var naturalScrollObserver: NSObjectProtocol?

    @Published public var isEnabled: Bool {
        didSet { defaults.set(isEnabled, forKey: Keys.isEnabled); notifyChange() }
    }
    @Published public var autoScrollEnabled: Bool {
        didSet { defaults.set(autoScrollEnabled, forKey: Keys.autoScrollEnabled); notifyChange() }
    }
    @Published public var perDeviceScrollEnabled: Bool {
        didSet { defaults.set(perDeviceScrollEnabled, forKey: Keys.perDeviceScrollEnabled); notifyChange() }
    }
    @Published public var systemNaturalScrolling: Bool {
        didSet { notifyChange() }
    }
    @Published public var triggerMode: TriggerMode {
        didSet { defaults.set(triggerMode.rawValue, forKey: Keys.triggerMode); notifyChange() }
    }
    @Published public var scrollAxes: ScrollAxes {
        didSet { defaults.set(scrollAxes.rawValue, forKey: Keys.scrollAxes); notifyChange() }
    }
    @Published public var deadzoneRadius: Double {
        didSet { defaults.set(deadzoneRadius, forKey: Keys.deadzoneRadius); notifyChange() }
    }
    @Published public var speedMultiplier: Double {
        didSet { defaults.set(speedMultiplier, forKey: Keys.speedMultiplier); notifyChange() }
    }
    @Published public var accelerationExponent: Double {
        didSet { defaults.set(accelerationExponent, forKey: Keys.accelerationExponent); notifyChange() }
    }
    @Published public var reverseDirection: Bool {
        didSet { defaults.set(reverseDirection, forKey: Keys.reverseDirection); notifyChange() }
    }
    @Published public var smartPassthrough: Bool {
        didSet { defaults.set(smartPassthrough, forKey: Keys.smartPassthrough); notifyChange() }
    }
    @Published public var threeFingerTapAutoScroll: Bool {
        didSet { defaults.set(threeFingerTapAutoScroll, forKey: Keys.threeFingerTapAutoScroll); notifyChange() }
    }
    @Published public var showReticle: Bool {
        didSet { defaults.set(showReticle, forKey: Keys.showReticle); notifyChange() }
    }
    @Published public var reticleSize: Double {
        didSet { defaults.set(reticleSize, forKey: Keys.reticleSize); notifyChange() }
    }
    @Published public var holdThresholdMs: Double {
        didSet { defaults.set(holdThresholdMs, forKey: Keys.holdThresholdMs); notifyChange() }
    }
    @Published public var excludedBundleIDs: [String] {
        didSet { defaults.set(excludedBundleIDs, forKey: Keys.excludedBundleIDs); notifyChange() }
    }
    @Published public var deviceProfiles: [String: DeviceScrollProfile] {
        didSet { saveCodable(deviceProfiles, forKey: Keys.deviceProfiles); notifyChange() }
    }
    @Published public var trackpadFallbackProfile: DeviceScrollProfile {
        didSet { saveCodable(trackpadFallbackProfile, forKey: Keys.trackpadFallbackProfile); notifyChange() }
    }
    @Published public var mouseFallbackProfile: DeviceScrollProfile {
        didSet { saveCodable(mouseFallbackProfile, forKey: Keys.mouseFallbackProfile); notifyChange() }
    }
    @Published public var verifiedMouseIDs: [String] {
        didSet { defaults.set(verifiedMouseIDs, forKey: Keys.verifiedMouseIDs) }
    }
    @Published public var ignoredDeviceIDs: [String] {
        didSet { defaults.set(ignoredDeviceIDs, forKey: Keys.ignoredDeviceIDs) }
    }
    @Published public var launchAtLogin: Bool = false

    public var onConfigChanged: ((EngineConfig) -> Void)?

    /// Initializes all published properties from `defaults` and subscribes to macOS scroll-direction changes.
    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        if defaults.object(forKey: Keys.isEnabled) != nil {
            self.isEnabled = defaults.bool(forKey: Keys.isEnabled)
        } else {
            self.isEnabled = true
        }

        if defaults.object(forKey: Keys.autoScrollEnabled) != nil {
            self.autoScrollEnabled = defaults.bool(forKey: Keys.autoScrollEnabled)
        } else {
            self.autoScrollEnabled = true
        }

        if defaults.object(forKey: Keys.perDeviceScrollEnabled) != nil {
            self.perDeviceScrollEnabled = defaults.bool(forKey: Keys.perDeviceScrollEnabled)
        } else {
            self.perDeviceScrollEnabled = true
        }

        self.systemNaturalScrolling = SystemScrollPreferences.isNaturalScrollingEnabled()

        if let raw = defaults.string(forKey: Keys.triggerMode), let mode = TriggerMode(rawValue: raw) {
            self.triggerMode = mode
        } else {
            self.triggerMode = .both
        }

        if let raw = defaults.string(forKey: Keys.scrollAxes), let axes = ScrollAxes(rawValue: raw) {
            self.scrollAxes = axes
        } else {
            self.scrollAxes = .omnidirectional
        }

        if defaults.object(forKey: Keys.deadzoneRadius) != nil {
            self.deadzoneRadius = defaults.double(forKey: Keys.deadzoneRadius)
        } else {
            self.deadzoneRadius = 14.0
        }

        if defaults.object(forKey: Keys.speedMultiplier) != nil {
            self.speedMultiplier = defaults.double(forKey: Keys.speedMultiplier)
        } else {
            self.speedMultiplier = 1.0
        }

        if defaults.object(forKey: Keys.accelerationExponent) != nil {
            self.accelerationExponent = defaults.double(forKey: Keys.accelerationExponent)
        } else {
            self.accelerationExponent = 1.65
        }

        self.reverseDirection = defaults.bool(forKey: Keys.reverseDirection)

        if defaults.object(forKey: Keys.smartPassthrough) != nil {
            self.smartPassthrough = defaults.bool(forKey: Keys.smartPassthrough)
        } else {
            self.smartPassthrough = true
        }

        if defaults.object(forKey: Keys.threeFingerTapAutoScroll) != nil {
            self.threeFingerTapAutoScroll = defaults.bool(forKey: Keys.threeFingerTapAutoScroll)
        } else {
            self.threeFingerTapAutoScroll = true
        }

        if defaults.object(forKey: Keys.showReticle) != nil {
            self.showReticle = defaults.bool(forKey: Keys.showReticle)
        } else {
            self.showReticle = true
        }

        if defaults.object(forKey: Keys.reticleSize) != nil {
            let stored = defaults.double(forKey: Keys.reticleSize)
            self.reticleSize = min(max(stored, 20.0), 60.0)
        } else {
            self.reticleSize = 30.0
        }

        if defaults.object(forKey: Keys.holdThresholdMs) != nil {
            self.holdThresholdMs = defaults.double(forKey: Keys.holdThresholdMs)
        } else {
            self.holdThresholdMs = 220.0
        }

        self.excludedBundleIDs = defaults.stringArray(forKey: Keys.excludedBundleIDs) ?? [
            "org.blenderfoundation.blender",
            "com.autodesk.fusion360"
        ]

        self.deviceProfiles = Self.loadCodable([String: DeviceScrollProfile].self, from: defaults, key: Keys.deviceProfiles) ?? [:]
        self.trackpadFallbackProfile = Self.loadCodable(DeviceScrollProfile.self, from: defaults, key: Keys.trackpadFallbackProfile)
            ?? .defaultTrackpadFallback()
        self.mouseFallbackProfile = Self.loadCodable(DeviceScrollProfile.self, from: defaults, key: Keys.mouseFallbackProfile)
            ?? .defaultMouseFallback()
        self.verifiedMouseIDs = defaults.stringArray(forKey: Keys.verifiedMouseIDs) ?? []
        self.ignoredDeviceIDs = defaults.stringArray(forKey: Keys.ignoredDeviceIDs) ?? []

        if Bundle.main.bundleURL.pathExtension == "app" {
            self.launchAtLogin = (SMAppService.mainApp.status == .enabled)
        }

        // Re-sync cached system preference whenever user toggles Natural Scrolling in System Settings.
        naturalScrollObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleSwipeScrollDirectionDidChange"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshSystemNaturalScrolling()
            }
        }
    }

    deinit {
        if let naturalScrollObserver {
            DistributedNotificationCenter.default().removeObserver(naturalScrollObserver)
        }
    }

    /// Re-reads macOS's global Natural Scrolling boolean and notifies `ScrollEngine` if it changed.
    public func refreshSystemNaturalScrolling() {
        let current = SystemScrollPreferences.isNaturalScrollingEnabled()
        if systemNaturalScrolling != current {
            systemNaturalScrolling = current
        }
    }

    /// Returns the persisted profile for `device`, or computes default rules for its `DeviceKind`.
    public func profile(for device: InputDeviceInfo) -> DeviceScrollProfile {
        if let existing = deviceProfiles[device.id] {
            return existing
        }
        return DeviceScrollProfile.defaultProfile(for: device)
    }

    /// Saves edits to either the Trackpad/Mouse fallback rule or an exact HID device profile.
    public func updateProfile(_ profile: DeviceScrollProfile) {
        if profile.id == DeviceScrollProfile.defaultTrackpadFallback().id {
            trackpadFallbackProfile = profile
        } else if profile.id == DeviceScrollProfile.defaultMouseFallback().id {
            mouseFallbackProfile = profile
        } else {
            deviceProfiles[profile.id] = profile
        }
    }

    /// Restores a single device or fallback profile back to factory defaults.
    public func resetProfile(forID id: String, kind: DeviceKind, name: String) {
        if id == DeviceScrollProfile.defaultTrackpadFallback().id {
            trackpadFallbackProfile = .defaultTrackpadFallback()
        } else if id == DeviceScrollProfile.defaultMouseFallback().id {
            mouseFallbackProfile = .defaultMouseFallback()
        } else {
            let info = InputDeviceInfo(
                id: id,
                name: name,
                kind: kind,
                transport: "",
                vendorID: -1,
                productID: -1,
                isBuiltIn: id == "builtin:trackpad"
            )
            deviceProfiles[id] = DeviceScrollProfile.defaultProfile(for: info)
        }
    }

    /// Registers or unregisters ScrollCraft as a macOS Login Item via `SMAppService`.
    public func setLaunchAtLogin(_ enabled: Bool) {
        guard Bundle.main.bundleURL.pathExtension == "app" else {
            launchAtLogin = false
            return
        }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        } catch {
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        }
    }

    /// Resets all feature toggles, sliders, per-device overrides, and hidden-device filters to defaults.
    public func resetDefaults() {
        isEnabled = true
        autoScrollEnabled = true
        perDeviceScrollEnabled = true
        triggerMode = .both
        scrollAxes = .omnidirectional
        deadzoneRadius = 14.0
        speedMultiplier = 1.0
        accelerationExponent = 1.65
        reverseDirection = false
        smartPassthrough = true
        threeFingerTapAutoScroll = true
        showReticle = true
        reticleSize = 30.0
        holdThresholdMs = 220.0
        deviceProfiles = [:]
        trackpadFallbackProfile = .defaultTrackpadFallback()
        mouseFallbackProfile = .defaultMouseFallback()
        ignoredDeviceIDs = []
    }

    /// Materializes a `Sendable` snapshot for `ScrollEngine` consumption off the main actor.
    public var engineConfig: EngineConfig {
        EngineConfig(
            isEnabled: isEnabled,
            autoScrollEnabled: autoScrollEnabled,
            perDeviceScrollEnabled: perDeviceScrollEnabled,
            systemNaturalScrolling: systemNaturalScrolling,
            triggerMode: triggerMode,
            scrollAxes: scrollAxes,
            deadzoneRadius: deadzoneRadius,
            speedMultiplier: speedMultiplier,
            accelerationExponent: accelerationExponent,
            reverseDirection: reverseDirection,
            smartPassthrough: smartPassthrough,
            threeFingerTapAutoScroll: threeFingerTapAutoScroll,
            showReticle: showReticle,
            reticleSize: reticleSize,
            holdThresholdMs: holdThresholdMs,
            excludedBundleIDs: Set(excludedBundleIDs),
            deviceProfiles: deviceProfiles,
            trackpadFallbackProfile: trackpadFallbackProfile,
            mouseFallbackProfile: mouseFallbackProfile
        )
    }

    /// Pushes the updated `EngineConfig` snapshot to the registered listener (`AppCoordinator`).
    private func notifyChange() {
        onConfigChanged?(engineConfig)
    }

    /// Encodes a `Codable` profile or map to JSON Data in `UserDefaults`.
    private func saveCodable<T: Encodable>(_ value: T, forKey key: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: key)
    }

    /// Decodes persisted JSON Data from `UserDefaults`, returning `nil` if absent or malformed.
    private static func loadCodable<T: Decodable>(_ type: T.Type, from defaults: UserDefaults, key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}
