// File: DeviceScrollSettings.swift (Module: ScrollCraftCore)
// Data models and pure math for per-device scroll rules, macOS global Natural Scrolling sync,
// Chromium swipe inversion flags, and CGEvent delta transformations.

import CoreGraphics
import Foundation

/// High-level hardware category used for icon presentation and fallback rules.
public enum DeviceKind: String, Codable, Sendable, Equatable {
    case trackpad
    case mouse

    /// Human-readable device category title shown in the UI.
    public var displayName: String {
        switch self {
        case .trackpad: return "Trackpad"
        case .mouse: return "Mouse"
        }
    }

    /// SF Symbol name representing the device type in device pickers.
    public var symbolName: String {
        switch self {
        case .trackpad: return "rectangle.and.hand.point.up.left"
        case .mouse: return "computermouse"
        }
    }
}

/// Direction override mode relative to macOS's global Natural Scrolling preference.
public enum ScrollDirectionMode: String, CaseIterable, Codable, Sendable {
    case system = "system"
    case natural = "natural"
    case classic = "classic"

    /// Segment label shown in the Scroll Devices control card.
    public var displayName: String {
        switch self {
        case .system: return "System"
        case .natural: return "Natural"
        case .classic: return "Classic"
        }
    }
}

/// Persistent per-device scroll customization profile (for an exact HID device or fallback).
public struct DeviceScrollProfile: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public var deviceName: String
    public var kind: DeviceKind
    public var verticalDirection: ScrollDirectionMode
    public var horizontalDirection: ScrollDirectionMode
    public var invertBrowserSwipe: Bool
    public var speedMultiplier: Double
    public var smoothScrolling: Bool

    /// Explicit JSON coding keys supporting backward-compatible decoding of older saved profiles.
    private enum CodingKeys: String, CodingKey {
        case id
        case deviceName
        case kind
        case verticalDirection
        case horizontalDirection
        case invertBrowserSwipe
        case speedMultiplier
        case smoothScrolling
    }

    /// Creates a device scroll profile with defaults suited to standard scroll customization.
    public init(
        id: String,
        deviceName: String,
        kind: DeviceKind,
        verticalDirection: ScrollDirectionMode = .system,
        horizontalDirection: ScrollDirectionMode = .system,
        invertBrowserSwipe: Bool = false,
        speedMultiplier: Double = 1.0,
        smoothScrolling: Bool = false
    ) {
        self.id = id
        self.deviceName = deviceName
        self.kind = kind
        self.verticalDirection = verticalDirection
        self.horizontalDirection = horizontalDirection
        self.invertBrowserSwipe = invertBrowserSwipe
        self.speedMultiplier = speedMultiplier
        self.smoothScrolling = smoothScrolling
    }

    /// Decodes a persisted JSON profile while filling missing fields (like `invertBrowserSwipe`) with safe defaults.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        deviceName = try container.decode(String.self, forKey: .deviceName)
        kind = try container.decode(DeviceKind.self, forKey: .kind)
        verticalDirection = try container.decodeIfPresent(ScrollDirectionMode.self, forKey: .verticalDirection) ?? .system
        horizontalDirection = try container.decodeIfPresent(ScrollDirectionMode.self, forKey: .horizontalDirection) ?? .system
        invertBrowserSwipe = try container.decodeIfPresent(Bool.self, forKey: .invertBrowserSwipe) ?? false
        speedMultiplier = try container.decodeIfPresent(Double.self, forKey: .speedMultiplier) ?? 1.0
        smoothScrolling = try container.decodeIfPresent(Bool.self, forKey: .smoothScrolling) ?? false
    }

    /// Fallback rule used for trackpad events whose specific HID sender wasn't identified.
    public static func defaultTrackpadFallback() -> DeviceScrollProfile {
        DeviceScrollProfile(
            id: "fallback:trackpad",
            deviceName: "Any Trackpad",
            kind: .trackpad,
            verticalDirection: .natural,
            horizontalDirection: .natural,
            speedMultiplier: 1.0,
            smoothScrolling: false
        )
    }

    /// Fallback rule used for mouse events whose specific HID sender wasn't identified.
    public static func defaultMouseFallback() -> DeviceScrollProfile {
        DeviceScrollProfile(
            id: "fallback:mouse",
            deviceName: "Any Mouse",
            kind: .mouse,
            verticalDirection: .classic,
            horizontalDirection: .system,
            speedMultiplier: 1.0,
            smoothScrolling: false
        )
    }

    /// Builds the default initial profile for a newly discovered HID device.
    public static func defaultProfile(for device: InputDeviceInfo) -> DeviceScrollProfile {
        DeviceScrollProfile(
            id: device.id,
            deviceName: device.name,
            kind: device.kind,
            verticalDirection: device.kind == .trackpad ? .natural : .classic,
            horizontalDirection: device.kind == .trackpad ? .natural : .system,
            speedMultiplier: 1.0,
            smoothScrolling: false
        )
    }
}

/// Reads macOS global input preferences from `NSGlobalDomain` / CoreFoundation preferences.
public enum SystemScrollPreferences {
    /// Reads macOS's global Natural Scrolling preference (`com.apple.swipescrolldirection`).
    /// macOS defaults to `true` when the key is absent.
    public static func isNaturalScrollingEnabled() -> Bool {
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        if let value = CFPreferencesCopyAppValue(
            "com.apple.swipescrolldirection" as CFString,
            kCFPreferencesAnyApplication
        ) as? Bool {
            return value
        }
        return true
    }
}

/// Pure helpers calculating scroll-delta negation and CoreGraphics swipe-inversion flags.
public enum ScrollDirectionMath {
    /// CoreGraphics field backing `NSEvent.isDirectionInvertedFromDevice`.
    public static let directionInvertedField = CGEventField(rawValue: 137)!

    /// Returns `true` when incoming OS scroll deltas must be negated to satisfy `mode` given `systemNatural`.
    public static func shouldFlip(mode: ScrollDirectionMode, systemNatural: Bool) -> Bool {
        switch mode {
        case .system:
            return false
        case .natural:
            return !systemNatural
        case .classic:
            return systemNatural
        }
    }

    /// Returns the `isDirectionInvertedFromDevice` flag (`0` or `1`) for Chromium trackpad
    /// history navigation, or `nil` to keep the system flag unchanged (mice).
    public static func directionInvertedValue(for profile: DeviceScrollProfile) -> Int64? {
        guard profile.kind == .trackpad else { return nil }
        return profile.invertBrowserSwipe ? 1 : 0
    }
}

/// Snapshot of all five vertical and horizontal scroll delta pairs stored on a CoreGraphics `.scrollWheel` event.
public struct ScrollDeltaValues: Sendable, Equatable {
    public var deltaY: Int64
    public var deltaX: Int64
    public var fixedY: Double
    public var fixedX: Double
    public var pointY: Int64
    public var pointX: Int64
    public var accelY: Double
    public var accelX: Double
    public var rawY: Double
    public var rawX: Double

    public init(
        deltaY: Int64,
        deltaX: Int64,
        fixedY: Double,
        fixedX: Double,
        pointY: Int64,
        pointX: Int64,
        accelY: Double,
        accelX: Double,
        rawY: Double,
        rawX: Double
    ) {
        self.deltaY = deltaY
        self.deltaX = deltaX
        self.fixedY = fixedY
        self.fixedX = fixedX
        self.pointY = pointY
        self.pointX = pointX
        self.accelY = accelY
        self.accelX = accelX
        self.rawY = rawY
        self.rawX = rawX
    }

    /// Applies axis inversions (`flipY`, `flipX`) and `speed` scaling uniformly across all delta representations.
    public func transformed(flipY: Bool, flipX: Bool, speed: Double) -> ScrollDeltaValues {
        // Clamp speed multiplier to prevent zeroed or overly extreme deltas.
        let clampedSpeed = min(max(speed, 0.1), 5.0)
        let yScale = (flipY ? -1.0 : 1.0) * clampedSpeed
        let xScale = (flipX ? -1.0 : 1.0) * clampedSpeed

        return ScrollDeltaValues(
            deltaY: scaleIntegerDelta(deltaY, scale: yScale),
            deltaX: scaleIntegerDelta(deltaX, scale: xScale),
            fixedY: fixedY * yScale,
            fixedX: fixedX * xScale,
            pointY: Int64((Double(pointY) * yScale).rounded()),
            pointX: Int64((Double(pointX) * xScale).rounded()),
            accelY: accelY * yScale,
            accelX: accelX * xScale,
            rawY: rawY * yScale,
            rawX: rawX * xScale
        )
    }

    /// Scales discrete integer wheel notches while guaranteeing non-zero input never rounds down to 0.
    private func scaleIntegerDelta(_ value: Int64, scale: Double) -> Int64 {
        guard value != 0 else { return 0 }
        let scaled = Int64((Double(value) * scale).rounded())
        if scaled != 0 {
            return scaled
        }
        let sign: Int64 = (Double(value) * scale) >= 0 ? 1 : -1
        return sign
    }
}
