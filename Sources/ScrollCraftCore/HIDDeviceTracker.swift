// File: HIDDeviceTracker.swift (Module: ScrollCraftCore)
// Discovers connected HID pointing devices (trackpads and mice) via IOKit, filters out keyboard-only
// 2.4G combo receivers until real mouse input arrives, and attributes live scroll events to devices.

import Foundation
import IOKit.hid

/// Snapshot describing a physical or built-in trackpad or mouse exposed by IOKit HID.
public struct InputDeviceInfo: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let kind: DeviceKind
    public let transport: String
    public let vendorID: Int
    public let productID: Int
    public let isBuiltIn: Bool
    public let hasKeyboardSibling: Bool

    public init(
        id: String,
        name: String,
        kind: DeviceKind,
        transport: String,
        vendorID: Int,
        productID: Int,
        isBuiltIn: Bool,
        hasKeyboardSibling: Bool = false
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.transport = transport
        self.vendorID = vendorID
        self.productID = productID
        self.isBuiltIn = isBuiltIn
        self.hasKeyboardSibling = hasKeyboardSibling
    }

    /// Builds a deterministic persistent identifier matching across launches and USB re-plugs.
    public static func stableID(
        name: String,
        kind: DeviceKind,
        vendorID: Int,
        productID: Int,
        isBuiltIn: Bool
    ) -> String {
        if isBuiltIn && kind == .trackpad {
            return "builtin:trackpad"
        }
        return "hid:\(vendorID):\(productID):\(name)"
    }
}

/// Tracks connected IOKit HID keyboards/mice/trackpads and correlates live scroll activity to devices.
public final class HIDDeviceTracker: @unchecked Sendable {
    /// Timestamped last hardware input observation for mouse or trackpad disambiguation.
    private struct RecentActivity {
        var deviceID: String
        var timestampNs: UInt64
    }

    /// Vendor/Product/Location tuple linking co-located keyboard and mouse HID interfaces on the same dongle.
    private struct HardwareSignature: Hashable {
        let vendorID: Int
        let productID: Int
        let locationID: Int
    }

    private let lock = NSLock()
    private var manager: IOHIDManager?
    private var runLoop: CFRunLoop?
    private var thread: Thread?

    private var deviceMap: [UnsafeRawPointer: InputDeviceInfo] = [:]
    private var keyboardSignatures: Set<HardwareSignature> = []
    private var verifiedMouseIDs: Set<String> = []
    private var connectedDevices: [InputDeviceInfo] = []
    private var lastMouseActivity: RecentActivity?
    private var lastTrackpadActivity: RecentActivity?

    public var onDevicesChanged: (@MainActor @Sendable ([InputDeviceInfo]) -> Void)?
    public var onMouseVerified: (@MainActor @Sendable (String) -> Void)?

    public init(initiallyVerifiedMouseIDs: Set<String> = []) {
        self.verifiedMouseIDs = initiallyVerifiedMouseIDs
    }

    deinit {
        stop()
    }

    /// Seeds previously verified mouse IDs (e.g. combo dongles confirmed by real mouse input) and rebuilds the list.
    public func setInitiallyVerifiedMouseIDs(_ ids: Set<String>) {
        lock.lock()
        verifiedMouseIDs.formUnion(ids)
        rebuildConnectedListLocked()
        let list = connectedDevices
        lock.unlock()
        notifyDevicesChanged(list)
    }

    public func currentDevices() -> [InputDeviceInfo] {
        lock.lock()
        let list = connectedDevices
        lock.unlock()
        return list
    }

    /// Starts the background `IOHIDManager` run loop thread watching device attach/remove/input events.
    public func start() {
        lock.lock()
        let alreadyStarted = (manager != nil)
        lock.unlock()
        if alreadyStarted { return }

        let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matching: [[String: Any]] = [
            [kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop, kIOHIDDeviceUsageKey: kHIDUsage_GD_Mouse],
            [kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop, kIOHIDDeviceUsageKey: kHIDUsage_GD_Pointer],
            [kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop, kIOHIDDeviceUsageKey: kHIDUsage_GD_Keyboard],
            [kIOHIDDeviceUsagePageKey: kHIDPage_Digitizer, kIOHIDDeviceUsageKey: kHIDUsage_Dig_TouchPad]
        ]
        IOHIDManagerSetDeviceMatchingMultiple(mgr, matching as CFArray)

        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(mgr, { context, _, _, device in
            guard let context else { return }
            Unmanaged<HIDDeviceTracker>.fromOpaque(context).takeUnretainedValue()
                .handleDeviceMatched(device)
        }, ctx)

        IOHIDManagerRegisterDeviceRemovalCallback(mgr, { context, _, _, device in
            guard let context else { return }
            Unmanaged<HIDDeviceTracker>.fromOpaque(context).takeUnretainedValue()
                .handleDeviceRemoved(device)
        }, ctx)

        IOHIDManagerRegisterInputValueCallback(mgr, { context, _, sender, value in
            guard let context, let sender else { return }
            let device = Unmanaged<IOHIDDevice>.fromOpaque(sender).takeUnretainedValue()
            Unmanaged<HIDDeviceTracker>.fromOpaque(context).takeUnretainedValue()
                .handleInput(from: device, value: value)
        }, ctx)

        lock.lock()
        self.manager = mgr
        lock.unlock()

        let box = SendableHIDManagerBox(manager: mgr)
        let hidThread = Thread { [weak self] in
            guard let self, let rl = CFRunLoopGetCurrent() else { return }
            self.lock.lock()
            self.runLoop = rl
            self.lock.unlock()

            IOHIDManagerScheduleWithRunLoop(box.manager, rl, CFRunLoopMode.defaultMode.rawValue)
            IOHIDManagerOpen(box.manager, IOOptionBits(kIOHIDOptionsTypeNone))
            self.refreshDeviceSnapshotLocked(from: box.manager)
            CFRunLoopRun()
        }
        hidThread.name = "com.scrollcraft.hid"
        hidThread.qualityOfService = QualityOfService.userInteractive

        lock.lock()
        self.thread = hidThread
        lock.unlock()

        hidThread.start()
    }

    /// Detaches HID callbacks, stops the dedicated HID run loop thread, and closes `IOHIDManager`.
    public func stop() {
        lock.lock()
        let mgr = manager
        let rl = runLoop
        manager = nil
        runLoop = nil
        thread = nil
        deviceMap.removeAll()
        keyboardSignatures.removeAll()
        lastMouseActivity = nil
        lastTrackpadActivity = nil
        lock.unlock()

        if let rl {
            if let mgr {
                IOHIDManagerUnscheduleFromRunLoop(mgr, rl, CFRunLoopMode.defaultMode.rawValue)
            }
            CFRunLoopStop(rl)
        }
        if let mgr {
            IOHIDManagerClose(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
        }
    }

    /// Resolves which connected device ID likely generated the incoming CGEvent scroll wheel event.
    public func resolveDevice(isContinuous: Bool, hasPhase: Bool, nowNs: UInt64) -> (deviceID: String?, kind: DeviceKind) {
        let isGestureLike = isContinuous || hasPhase

        lock.lock()
        let mouseAct = lastMouseActivity
        let trackpadAct = lastTrackpadActivity
        let devices = connectedDevices
        lock.unlock()

        let recencyWindowNs: UInt64 = 450_000_000 // 450 ms

        if !isGestureLike {
            if let mouseAct, nowNs >= mouseAct.timestampNs, (nowNs - mouseAct.timestampNs) <= recencyWindowNs {
                return (mouseAct.deviceID, .mouse)
            }
            let mice = devices.filter { $0.kind == .mouse }
            if mice.count == 1 {
                return (mice[0].id, .mouse)
            }
            return (nil, .mouse)
        }

        // Continuous or phased scroll: usually Trackpad, or Magic Mouse / smooth-scrolling mouse if active more recently.
        if let mouseAct, nowNs >= mouseAct.timestampNs, (nowNs - mouseAct.timestampNs) <= 120_000_000 {
            let trackpadTime = trackpadAct?.timestampNs ?? 0
            if mouseAct.timestampNs > trackpadTime {
                return (mouseAct.deviceID, .mouse)
            }
        }

        if let trackpadAct, nowNs >= trackpadAct.timestampNs, (nowNs - trackpadAct.timestampNs) <= recencyWindowNs {
            return (trackpadAct.deviceID, .trackpad)
        }

        if let builtInTrackpad = devices.first(where: { $0.kind == .trackpad }) {
            return (builtInTrackpad.id, .trackpad)
        }

        return (nil, .trackpad)
    }

    /// Registers matching keyboards (for combo-receiver filtering) and adds pointing devices to `deviceMap`.
    private func handleDeviceMatched(_ device: IOHIDDevice) {
        if isKeyboardInterface(device) {
            if let sig = hardwareSignature(device) {
                lock.lock()
                let inserted = keyboardSignatures.insert(sig).inserted
                if inserted, let mgr = manager {
                    lock.unlock()
                    refreshDeviceSnapshotLocked(from: mgr)
                    return
                }
                lock.unlock()
            }
            return
        }

        guard let info = makeDeviceInfo(device) else { return }
        let key = Unmanaged.passUnretained(device).toOpaque()

        lock.lock()
        deviceMap[key] = info
        rebuildConnectedListLocked()
        let list = connectedDevices
        lock.unlock()

        notifyDevicesChanged(list)
    }

    /// Removes detached HID devices from `deviceMap` and notifies UI observers.
    private func handleDeviceRemoved(_ device: IOHIDDevice) {
        let key = Unmanaged.passUnretained(device).toOpaque()

        lock.lock()
        deviceMap.removeValue(forKey: key)
        rebuildConnectedListLocked()
        let list = connectedDevices
        lock.unlock()

        notifyDevicesChanged(list)
    }

    /// Records pointer/wheel activity timestamps and promotes verified combo-dongle mice when real mouse input arrives.
    private func handleInput(from device: IOHIDDevice, value: IOHIDValue) {
        let elem = IOHIDValueGetElement(value)
        let usagePage = Int(IOHIDElementGetUsagePage(elem))
        let usage = Int(IOHIDElementGetUsage(elem))

        let isPointerOrWheelElement =
            (usagePage == kHIDPage_GenericDesktop && (
                usage == kHIDUsage_GD_X ||
                usage == kHIDUsage_GD_Y ||
                usage == kHIDUsage_GD_Z ||
                usage == kHIDUsage_GD_Wheel
            )) ||
            (usagePage == kHIDPage_Button) ||
            (usagePage == kHIDPage_Digitizer)

        guard isPointerOrWheelElement else { return }

        let key = Unmanaged.passUnretained(device).toOpaque()
        let nowNs = DispatchTime.now().uptimeNanoseconds
        var newlyVerifiedID: String?
        var updatedList: [InputDeviceInfo]?

        lock.lock()
        let info: InputDeviceInfo?
        if let cached = deviceMap[key] {
            info = cached
        } else if !isKeyboardInterface(device), let created = makeDeviceInfo(device) {
            deviceMap[key] = created
            rebuildConnectedListLocked()
            info = created
        } else {
            info = nil
        }

        if let info {
            let activity = RecentActivity(deviceID: info.id, timestampNs: nowNs)
            switch info.kind {
            case .mouse:
                lastMouseActivity = activity
                if verifiedMouseIDs.insert(info.id).inserted {
                    newlyVerifiedID = info.id
                    rebuildConnectedListLocked()
                    updatedList = connectedDevices
                }
            case .trackpad:
                lastTrackpadActivity = activity
            }
        }
        lock.unlock()

        if let newlyVerifiedID, let cb = onMouseVerified {
            Task { @MainActor in cb(newlyVerifiedID) }
        }
        if let updatedList {
            notifyDevicesChanged(updatedList)
        }
    }

    /// Re-enumerates all matched IOKit HID interfaces to rebuild `keyboardSignatures` and `deviceMap`.
    private func refreshDeviceSnapshotLocked(from mgr: IOHIDManager) {
        guard let cfDevices = IOHIDManagerCopyDevices(mgr) else { return }
        let count = CFSetGetCount(cfDevices)
        guard count > 0 else { return }
        let rawValues = UnsafeMutablePointer<UnsafeRawPointer?>.allocate(capacity: count)
        defer { rawValues.deallocate() }
        CFSetGetValues(cfDevices, rawValues)

        var devs: [IOHIDDevice] = []
        devs.reserveCapacity(count)
        for i in 0..<count {
            guard let ptr = rawValues[i] else { continue }
            devs.append(Unmanaged<IOHIDDevice>.fromOpaque(ptr).takeUnretainedValue())
        }

        lock.lock()
        keyboardSignatures.removeAll()
        for dev in devs where isKeyboardInterface(dev) {
            if let sig = hardwareSignature(dev) {
                keyboardSignatures.insert(sig)
            }
        }
        deviceMap.removeAll()
        for (idx, dev) in devs.enumerated() where !isKeyboardInterface(dev) {
            guard let ptr = rawValues[idx] else { continue }
            if let info = makeDeviceInfo(dev) {
                deviceMap[ptr] = info
            }
        }
        rebuildConnectedListLocked()
        let list = connectedDevices
        lock.unlock()

        notifyDevicesChanged(list)
    }

    /// Rebuilds the sorted `connectedDevices` array while hiding unverified keyboard-combo receivers.
    private func rebuildConnectedListLocked() {
        var unique: [String: InputDeviceInfo] = [:]
        for info in deviceMap.values {
            if info.kind == .mouse && info.hasKeyboardSibling && !verifiedMouseIDs.contains(info.id) {
                // Combo USB dongles (such as 2.4G keyboard receivers) advertise a dormant 1/2 mouse interface.
                // Only expose them once actual mouse movement, clicks, or scroll wheel input is observed.
                continue
            }
            unique[info.id] = info
        }
        connectedDevices = unique.values.sorted { lhs, rhs in
            if lhs.kind != rhs.kind {
                return lhs.kind == .trackpad
            }
            let cmp = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if cmp != .orderedSame {
                return cmp == .orderedAscending
            }
            return lhs.id < rhs.id
        }
    }

    /// Dispatches updated device lists asynchronously onto `@MainActor`.
    private func notifyDevicesChanged(_ devices: [InputDeviceInfo]) {
        guard let cb = onDevicesChanged else { return }
        Task { @MainActor in cb(devices) }
    }

    /// Returns `true` when the HID interface advertises GenericDesktop Keyboard usage.
    private func isKeyboardInterface(_ device: IOHIDDevice) -> Bool {
        let usagePage = (IOHIDDeviceGetProperty(device, kIOHIDPrimaryUsagePageKey as CFString) as? Int) ?? 0
        let usage = (IOHIDDeviceGetProperty(device, kIOHIDPrimaryUsageKey as CFString) as? Int) ?? 0
        return usagePage == kHIDPage_GenericDesktop && usage == kHIDUsage_GD_Keyboard
    }

    /// Extracts `(vendorID, productID, locationID)` so sibling HID interfaces on the same USB receiver match.
    private func hardwareSignature(_ device: IOHIDDevice) -> HardwareSignature? {
        let vendorID = (IOHIDDeviceGetProperty(device, kIOHIDVendorIDKey as CFString) as? Int) ?? -1
        let productID = (IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? Int) ?? -1
        let locationID = (IOHIDDeviceGetProperty(device, kIOHIDLocationIDKey as CFString) as? Int) ?? -1
        guard vendorID != -1 || locationID != -1 else { return nil }
        return HardwareSignature(vendorID: vendorID, productID: productID, locationID: locationID)
    }

    /// Inspects HID properties and elements to construct an `InputDeviceInfo`, filtering non-pointer interfaces.
    private func makeDeviceInfo(_ device: IOHIDDevice) -> InputDeviceInfo? {
        let rawName = (IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let transport = (IOHIDDeviceGetProperty(device, kIOHIDTransportKey as CFString) as? String) ?? "Unknown"
        let vendorID = (IOHIDDeviceGetProperty(device, kIOHIDVendorIDKey as CFString) as? Int) ?? -1
        let productID = (IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? Int) ?? -1
        let isBuiltIn = (IOHIDDeviceGetProperty(device, kIOHIDBuiltInKey as CFString) as? Bool) ?? false
        let usagePage = (IOHIDDeviceGetProperty(device, kIOHIDPrimaryUsagePageKey as CFString) as? Int) ?? 0
        let usage = (IOHIDDeviceGetProperty(device, kIOHIDPrimaryUsageKey as CFString) as? Int) ?? 0

        let lowered = (rawName ?? "").lowercased()
        let isTrackpad =
            (usagePage == kHIDPage_Digitizer && usage == kHIDUsage_Dig_TouchPad) ||
            lowered.contains("trackpad") ||
            (isBuiltIn && transport == "FIFO")

        let kind: DeviceKind = isTrackpad ? .trackpad : .mouse
        if kind == .mouse {
            // Verify this pointing interface actually exposes X/Y or Wheel elements (not a stray vendor/audio control).
            let elements = (IOHIDDeviceCopyMatchingElements(device, nil, IOOptionBits(kIOHIDOptionsTypeNone)) as? [IOHIDElement]) ?? []
            let hasPointerElements = elements.contains { elem in
                let p = Int(IOHIDElementGetUsagePage(elem))
                let u = Int(IOHIDElementGetUsage(elem))
                return p == kHIDPage_GenericDesktop && (u == kHIDUsage_GD_X || u == kHIDUsage_GD_Y || u == kHIDUsage_GD_Wheel)
            }
            if !hasPointerElements {
                return nil
            }
        }

        let hasKeyboardSibling: Bool
        if kind == .mouse, let sig = hardwareSignature(device) {
            hasKeyboardSibling = keyboardSignatures.contains(sig) || lowered.contains("receiver") || lowered.contains("keyboard")
        } else {
            hasKeyboardSibling = false
        }

        let displayName: String
        if isBuiltIn && kind == .trackpad {
            displayName = "Built-in Trackpad"
        } else if let rawName, !rawName.isEmpty {
            displayName = rawName
        } else {
            displayName = kind == .trackpad ? "External Trackpad" : "External Mouse"
        }

        let stableID = InputDeviceInfo.stableID(
            name: displayName,
            kind: kind,
            vendorID: vendorID,
            productID: productID,
            isBuiltIn: isBuiltIn
        )

        return InputDeviceInfo(
            id: stableID,
            name: displayName,
            kind: kind,
            transport: transport,
            vendorID: vendorID,
            productID: productID,
            isBuiltIn: isBuiltIn,
            hasKeyboardSibling: hasKeyboardSibling
        )
    }
}

/// `@unchecked Sendable` wrapper transferring the `IOHIDManager` handle onto its dedicated run-loop thread.
private struct SendableHIDManagerBox: @unchecked Sendable {
    let manager: IOHIDManager
}
