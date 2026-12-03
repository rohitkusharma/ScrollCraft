import Foundation
import ServiceManagement

public enum TriggerMode: String, CaseIterable, Codable, Sendable {
    case both = "both"
    case toggleOnly = "toggleOnly"
    case holdOnly = "holdOnly"

    public var displayName: String {
        switch self {
        case .both: return "Smart (Click Toggle + Hold)"
        case .toggleOnly: return "Click to Toggle Only"
        case .holdOnly: return "Hold to Scroll Only"
        }
    }
}

public enum ScrollAxes: String, CaseIterable, Codable, Sendable {
    case omnidirectional = "omnidirectional"
    case verticalOnly = "verticalOnly"

    public var displayName: String {
        switch self {
        case .omnidirectional: return "Vertical & Horizontal"
        case .verticalOnly: return "Vertical Only"
        }
    }
}

public struct EngineConfig: Sendable, Equatable {
    public var isEnabled: Bool
    public var triggerMode: TriggerMode
    public var scrollAxes: ScrollAxes
    public var deadzoneRadius: Double
    public var speedMultiplier: Double
    public var accelerationExponent: Double
    public var reverseDirection: Bool
    public var smartPassthrough: Bool
    public var showReticle: Bool
    public var reticleSize: Double
    public var holdThresholdMs: Double
    public var excludedBundleIDs: Set<String>

    public init(
        isEnabled: Bool = true,
        triggerMode: TriggerMode = .both,
        scrollAxes: ScrollAxes = .omnidirectional,
        deadzoneRadius: Double = 14.0,
        speedMultiplier: Double = 1.0,
        accelerationExponent: Double = 1.65,
        reverseDirection: Bool = false,
        smartPassthrough: Bool = true,
        showReticle: Bool = true,
        reticleSize: Double = 30.0,
        holdThresholdMs: Double = 220.0,
        excludedBundleIDs: Set<String> = []
    ) {
        self.isEnabled = isEnabled
        self.triggerMode = triggerMode
        self.scrollAxes = scrollAxes
        self.deadzoneRadius = deadzoneRadius
        self.speedMultiplier = speedMultiplier
        self.accelerationExponent = accelerationExponent
        self.reverseDirection = reverseDirection
        self.smartPassthrough = smartPassthrough
        self.showReticle = showReticle
        self.reticleSize = reticleSize
        self.holdThresholdMs = holdThresholdMs
        self.excludedBundleIDs = excludedBundleIDs
    }
}

@MainActor
public final class AutoScrollSettings: ObservableObject {
    private enum Keys {
        static let isEnabled = "isEnabled"
        static let triggerMode = "triggerMode"
        static let scrollAxes = "scrollAxes"
        static let deadzoneRadius = "deadzoneRadius"
        static let speedMultiplier = "speedMultiplier"
        static let accelerationExponent = "accelerationExponent"
        static let reverseDirection = "reverseDirection"
        static let smartPassthrough = "smartPassthrough"
        static let showReticle = "showReticle"
        static let reticleSize = "reticleSize"
        static let holdThresholdMs = "holdThresholdMs"
        static let excludedBundleIDs = "excludedBundleIDs"
    }

    private let defaults: UserDefaults

    @Published public var isEnabled: Bool {
        didSet { defaults.set(isEnabled, forKey: Keys.isEnabled); notifyChange() }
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
    @Published public var launchAtLogin: Bool = false

    public var onConfigChanged: ((EngineConfig) -> Void)?

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        if defaults.object(forKey: Keys.isEnabled) != nil {
            self.isEnabled = defaults.bool(forKey: Keys.isEnabled)
        } else {
            self.isEnabled = true
        }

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

        if Bundle.main.bundleURL.pathExtension == "app" {
            self.launchAtLogin = (SMAppService.mainApp.status == .enabled)
        }
    }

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

    public func resetDefaults() {
        isEnabled = true
        triggerMode = .both
        scrollAxes = .omnidirectional
        deadzoneRadius = 14.0
        speedMultiplier = 1.0
        accelerationExponent = 1.65
        reverseDirection = false
        smartPassthrough = true
        showReticle = true
        reticleSize = 30.0
        holdThresholdMs = 220.0
    }

    public var engineConfig: EngineConfig {
        EngineConfig(
            isEnabled: isEnabled,
            triggerMode: triggerMode,
            scrollAxes: scrollAxes,
            deadzoneRadius: deadzoneRadius,
            speedMultiplier: speedMultiplier,
            accelerationExponent: accelerationExponent,
            reverseDirection: reverseDirection,
            smartPassthrough: smartPassthrough,
            showReticle: showReticle,
            reticleSize: reticleSize,
            holdThresholdMs: holdThresholdMs,
            excludedBundleIDs: Set(excludedBundleIDs)
        )
    }

    private func notifyChange() {
        onConfigChanged?(engineConfig)
    }
}
