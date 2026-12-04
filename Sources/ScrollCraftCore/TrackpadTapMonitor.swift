// File: TrackpadTapMonitor.swift (Module: ScrollCraftCore)
// Detects quick 3-finger trackpad taps via MultitouchSupport touch frames to toggle
// sticky auto-scroll mode cleanly without intercepting normal 2-finger scrolling or swipes.

import Darwin
import Foundation

/// Normalized contact sample (`x`/`y` in `[0, 1]`) extracted from an `MTTouch` frame.
public struct TouchSample: Sendable, Equatable {
    public let id: Int32
    public let state: Int32
    public let x: Float
    public let y: Float

    /// Initializes a normalized touch contact sample.
    public init(id: Int32, state: Int32, x: Float, y: Float) {
        self.id = id
        self.state = state
        self.x = x
        self.y = y
    }
}

/// Pure detector for quick 3-finger trackpad taps (rejects 1/2/4+ finger touches and 3-finger swipes).
public struct ThreeFingerTapDetector: Sendable {
    public var maxTapDuration: Double
    public var maxTapMovement: Float
    public var cooldown: Double

    /// Session accumulators tracking peak finger count and finger travel from touch-down to lift-off.
    private var inSession = false
    private var sessionStart: Double = 0
    private var maxFingers = 0
    private var initialPositions: [Int32: (x: Float, y: Float)] = [:]
    private var maxDisplacement: Float = 0
    private var lastTriggerTimestamp: Double = -.infinity

    /// Configures duration, normalized finger displacement, and re-trigger cooldown thresholds.
    public init(
        maxTapDuration: Double = 0.35,
        maxTapMovement: Float = 0.055,
        cooldown: Double = 0.25
    ) {
        self.maxTapDuration = maxTapDuration
        self.maxTapMovement = maxTapMovement
        self.cooldown = cooldown
    }

    /// Clears transient session state so the next touch sequence starts fresh.
    public mutating func reset() {
        inSession = false
        sessionStart = 0
        maxFingers = 0
        initialPositions.removeAll(keepingCapacity: true)
        maxDisplacement = 0
    }

    /// Consumes one multitouch frame and returns `true` on lift-off if the gesture was a clean 3-finger tap.
    public mutating func processFrame(timestamp: Double, touches: [TouchSample]) -> Bool {
        // MultitouchSupport states: 4 = makeTouch, 5 = touching
        let active = touches.filter { $0.state == 4 || $0.state == 5 }

        if !active.isEmpty {
            // Start a new touch session on the first active contact, or update peak finger count.
            if !inSession {
                inSession = true
                sessionStart = timestamp
                maxFingers = active.count
                initialPositions.removeAll(keepingCapacity: true)
                maxDisplacement = 0
            } else {
                maxFingers = max(maxFingers, active.count)
            }

            // Record each finger's initial coordinate and track the furthest travel distance.
            for touch in active {
                if let origin = initialPositions[touch.id] {
                    let dist = hypot(touch.x - origin.x, touch.y - origin.y)
                    if dist > maxDisplacement {
                        maxDisplacement = dist
                    }
                } else {
                    initialPositions[touch.id] = (touch.x, touch.y)
                }
            }
            return false
        }

        // Ignore empty frames when no contact session is active.
        guard inSession else { return false }

        // Evaluate whether the completed touch session satisfied finger count, timing, travel, and cooldown.
        let duration = timestamp - sessionStart
        let matched =
            maxFingers == 3 &&
            duration >= 0 &&
            duration <= maxTapDuration &&
            maxDisplacement <= maxTapMovement &&
            (timestamp - lastTriggerTimestamp) >= cooldown

        reset()

        if matched {
            lastTriggerTimestamp = timestamp
            return true
        }
        return false
    }
}

/// 64-bit MultitouchSupport MTTouch ABI layout (96 bytes).
public struct MTTouch {
    public var frame: Int32
    public var timestamp: Double
    public var identifier: Int32
    public var state: Int32
    public var fingerID: Int32
    public var handID: Int32
    public var normalizedX: Float
    public var normalizedY: Float
    public var normalizedVelX: Float
    public var normalizedVelY: Float
    public var size: Float
    public var unknown1: Int32
    public var angle: Float
    public var majorAxis: Float
    public var minorAxis: Float
    public var absoluteX: Float
    public var absoluteY: Float
    public var absoluteVelX: Float
    public var absoluteVelY: Float
    public var unknown2: Int32
    public var unknown3: Int32
    public var zTotal: Float
}

/// C callback function pointer signatures resolved dynamically via `dlsym`.
private typealias MTContactCallback = @convention(c) (
    UnsafeMutableRawPointer?,
    UnsafeRawPointer?,
    Int32,
    Double,
    Int32
) -> Int32

private typealias MTCreateListFn = @convention(c) () -> Unmanaged<CFArray>?
private typealias MTRegisterCallbackFn = @convention(c) (UnsafeMutableRawPointer?, MTContactCallback) -> Void
private typealias MTUnregisterCallbackFn = @convention(c) (UnsafeMutableRawPointer?, MTContactCallback) -> Void
private typealias MTDeviceControlFn = @convention(c) (UnsafeMutableRawPointer?) -> Void

/// Thread-safe singleton bridge routing C multitouch callbacks to the active `TrackpadTapMonitor`.
private final class MultitouchRegistry: @unchecked Sendable {
    static let shared = MultitouchRegistry()

    private let lock = NSLock()
    private weak var activeMonitor: TrackpadTapMonitor?

    /// Sets the active monitor receiving hardware touch frames.
    func register(_ monitor: TrackpadTapMonitor) {
        lock.lock()
        activeMonitor = monitor
        lock.unlock()
    }

    /// Detaches `monitor` when stopped or deallocated.
    func unregister(_ monitor: TrackpadTapMonitor) {
        lock.lock()
        if activeMonitor === monitor {
            activeMonitor = nil
        }
        lock.unlock()
    }

    /// Binds raw `MTTouch` pointer memory and forwards frames into Swift safely.
    func forward(rawData: UnsafeRawPointer?, count: Int32, timestamp: Double) {
        lock.lock()
        let monitor = activeMonitor
        lock.unlock()
        let touchesPtr = rawData?.assumingMemoryBound(to: MTTouch.self)
        monitor?.handleFrame(touchesPtr: touchesPtr, count: count, timestamp: timestamp)
    }
}

/// Global `@convention(c)` trampoline passed directly to `MTRegisterContactFrameCallback`.
private let mtContactTrampoline: MTContactCallback = { _, data, numFingers, timestamp, _ in
    MultitouchRegistry.shared.forward(rawData: data, count: numFingers, timestamp: timestamp)
    return 0
}

/// Dynamically loads `MultitouchSupport.framework` to passively detect 3-finger trackpad taps.
public final class TrackpadTapMonitor: @unchecked Sendable {
    private let lock = NSLock()
    private var detector = ThreeFingerTapDetector()
    private var dlHandle: UnsafeMutableRawPointer?
    private var startedDevices: [AnyObject] = []
    private var isRunning = false

    private let onThreeFingerTap: @Sendable () -> Void

    /// Stores the callback triggered whenever a clean 3-finger tap completes.
    public init(onThreeFingerTap: @escaping @Sendable () -> Void) {
        self.onThreeFingerTap = onThreeFingerTap
    }

    deinit {
        stop()
    }

    /// Attaches passive frame callbacks to all MultitouchSupport trackpad devices.
    @discardableResult
    public func start() -> Bool {
        lock.lock()
        if isRunning {
            lock.unlock()
            return true
        }
        lock.unlock()

        // Dynamically load MultitouchSupport so ScrollCraft stays link-time independent of private frameworks.
        let frameworkPath = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"
        guard let handle = dlopen(frameworkPath, RTLD_LAZY) else {
            return false
        }

        // Resolve device enumeration, callback registration, and start symbols.
        guard let createListSym = dlsym(handle, "MTDeviceCreateList"),
              let registerSym = dlsym(handle, "MTRegisterContactFrameCallback"),
              let startSym = dlsym(handle, "MTDeviceStart") else {
            dlclose(handle)
            return false
        }

        let createList = unsafeBitCast(createListSym, to: MTCreateListFn.self)
        let registerCallback = unsafeBitCast(registerSym, to: MTRegisterCallbackFn.self)
        let startDevice = unsafeBitCast(startSym, to: MTDeviceControlFn.self)

        guard let cfList = createList()?.takeRetainedValue() else {
            dlclose(handle)
            return false
        }

        let count = CFArrayGetCount(cfList)
        guard count > 0 else {
            dlclose(handle)
            return false
        }

        MultitouchRegistry.shared.register(self)

        // Start passive frame streaming on every discovered trackpad surface.
        var devices: [AnyObject] = []
        for idx in 0..<count {
            guard let ptr = CFArrayGetValueAtIndex(cfList, idx) else { continue }
            let obj = Unmanaged<AnyObject>.fromOpaque(ptr).takeUnretainedValue()
            let devPtr = UnsafeMutableRawPointer(mutating: ptr)
            registerCallback(devPtr, mtContactTrampoline)
            startDevice(devPtr)
            devices.append(obj)
        }

        lock.lock()
        self.dlHandle = handle
        self.startedDevices = devices
        self.detector.reset()
        self.isRunning = !devices.isEmpty
        let running = self.isRunning
        lock.unlock()

        return running
    }

    /// Unregisters contact callbacks, stops multitouch device streams, and closes the dynamic handle.
    public func stop() {
        MultitouchRegistry.shared.unregister(self)

        lock.lock()
        let handle = dlHandle
        let devices = startedDevices
        dlHandle = nil
        startedDevices.removeAll()
        detector.reset()
        isRunning = false
        lock.unlock()

        if let handle {
            if let unregisterSym = dlsym(handle, "MTUnregisterContactFrameCallback"),
               let stopSym = dlsym(handle, "MTDeviceStop") {
                let unregisterCallback = unsafeBitCast(unregisterSym, to: MTUnregisterCallbackFn.self)
                let stopDevice = unsafeBitCast(stopSym, to: MTDeviceControlFn.self)
                for obj in devices {
                    let devPtr = Unmanaged.passUnretained(obj).toOpaque()
                    unregisterCallback(devPtr, mtContactTrampoline)
                    stopDevice(devPtr)
                }
            }
            dlclose(handle)
        }
    }

    /// Converts raw `MTTouch` array entries into `TouchSample`s and evaluates 3-finger tap completion.
    fileprivate func handleFrame(touchesPtr: UnsafePointer<MTTouch>?, count: Int32, timestamp: Double) {
        var samples: [TouchSample] = []
        if let touchesPtr, count > 0 {
            let safeCount = min(Int(count), 16)
            samples.reserveCapacity(safeCount)
            for i in 0..<safeCount {
                let t = touchesPtr[i]
                samples.append(TouchSample(id: t.identifier, state: t.state, x: t.normalizedX, y: t.normalizedY))
            }
        }

        lock.lock()
        let triggered = detector.processFrame(timestamp: timestamp, touches: samples)
        lock.unlock()

        if triggered {
            onThreeFingerTap()
        }
    }
}
