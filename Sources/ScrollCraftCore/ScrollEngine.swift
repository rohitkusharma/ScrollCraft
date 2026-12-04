// File: ScrollEngine.swift (Module: ScrollCraftCore)
// Core CoreGraphics CGEventTap interceptor and 120 Hz scroll synthesis engine powering
// per-device Natural/Classic scrolling, Chromium swipe direction control, smooth wheel interpolation,
// middle-click auto-scroll, and 3-finger trackpad tap activation.

import AppKit
import CoreGraphics
import Foundation

/// Main-actor UI/HUD callbacks emitted by `ScrollEngine` as auto-scroll or event tap state changes.
public struct EngineCallbacks: Sendable {
    public var onActivated: @MainActor @Sendable (CGPoint, Bool) -> Void
    public var onDirectionChanged: @MainActor @Sendable (ReticleDirection, Bool) -> Void
    public var onDeactivated: @MainActor @Sendable () -> Void
    public var onTapStatusChanged: @MainActor @Sendable (Bool) -> Void

    /// Stores callback closures invoked on reticle activation, arrow update, deactivation, and tap state changes.
    public init(
        onActivated: @escaping @MainActor @Sendable (CGPoint, Bool) -> Void,
        onDirectionChanged: @escaping @MainActor @Sendable (ReticleDirection, Bool) -> Void,
        onDeactivated: @escaping @MainActor @Sendable () -> Void,
        onTapStatusChanged: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
        self.onActivated = onActivated
        self.onDirectionChanged = onDirectionChanged
        self.onDeactivated = onDeactivated
        self.onTapStatusChanged = onTapStatusChanged
    }
}

/// Real-time input engine managing the global `CGEventTap`, timers, smooth-scroll accumulator, and 3-finger tap monitor.
public final class ScrollEngine: @unchecked Sendable {
    /// Custom `eventSourceUserData` tag marking synthetic events posted by ScrollCraft so the tap passes them through.
    private static let syntheticTag: Int64 = 0x53435246 // "SCRF"

    private let stateLock = NSLock()
    private let stateMachine = ScrollStateMachine()
    private var config: EngineConfig
    private let callbacks: EngineCallbacks
    private let hidTracker: HIDDeviceTracker

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var tapRunLoop: CFRunLoop?
    private var tapThread: Thread?

    /// Dedicated high-priority GCD queues and HID event source for timers, AX hit-testing, and synthetic events.
    private let timerQueue = DispatchQueue(label: "com.scrollcraft.timer", qos: .userInteractive)
    private let axQueue = DispatchQueue(label: "com.scrollcraft.ax", qos: .userInteractive)
    private let eventSource = CGEventSource(stateID: .hidSystemState)

    private var scrollTimer: DispatchSourceTimer?
    private var smoothTimer: DispatchSourceTimer?
    private var holdWorkItem: DispatchWorkItem?
    private var pendingAXGroup: DispatchGroup?
    private var pressGeneration: UInt64 = 0

    /// Fractional pixel remainder accumulators and state tracking across 120 Hz timer ticks.
    private var accumX: Double = 0
    private var accumY: Double = 0
    private var smoothAccumX: Double = 0
    private var smoothAccumY: Double = 0
    private var lastTickNs: UInt64 = 0
    private var lastPointerPoint: CGPoint = .zero
    private var lastReportedDirection: ReticleDirection = .idle
    private var frontmostBundleID: String?
    private var isActiveScrollUI = false
    private var tapMonitor: TrackpadTapMonitor?

    /// Creates a `ScrollEngine` bound to initial config, UI callbacks, and an HID device tracker.
    public init(
        config: EngineConfig,
        callbacks: EngineCallbacks,
        hidTracker: HIDDeviceTracker = HIDDeviceTracker()
    ) {
        self.config = config
        self.callbacks = callbacks
        self.hidTracker = hidTracker
    }

    /// Applies updated configuration snapshots safely, toggling 3-finger tap monitoring and halting active timers if disabled.
    public func updateConfig(_ newConfig: EngineConfig) {
        var shouldDeactivate = false
        var shouldStartMonitor = false
        var shouldStopMonitor = false

        stateLock.lock()
        self.config = newConfig
        let tapRunning = (eventTap != nil)
        let wantsThreeFinger = newConfig.isEnabled && newConfig.autoScrollEnabled && newConfig.threeFingerTapAutoScroll && tapRunning
        if wantsThreeFinger && tapMonitor == nil {
            shouldStartMonitor = true
        } else if !wantsThreeFinger && tapMonitor != nil {
            shouldStopMonitor = true
        }

        if (!newConfig.isEnabled || !newConfig.autoScrollEnabled) && stateMachine.state != .idle {
            stateMachine.reset()
            pressGeneration &+= 1
            holdWorkItem?.cancel()
            holdWorkItem = nil
            stopScrollTimerLocked()
            shouldDeactivate = isActiveScrollUI
            isActiveScrollUI = false
        }
        if !newConfig.isEnabled || !newConfig.perDeviceScrollEnabled {
            stopSmoothTimerLocked()
        }
        stateLock.unlock()

        if shouldStartMonitor {
            startTrackpadTapMonitor()
        } else if shouldStopMonitor {
            stopTrackpadTapMonitor()
        }

        if shouldDeactivate {
            let cb = callbacks.onDeactivated
            Task { @MainActor in cb() }
        }
    }

    /// Updates the cached bundle identifier of the current foreground application for exclusion checks.
    public func updateFrontmostBundleID(_ bundleID: String?) {
        stateLock.lock()
        frontmostBundleID = bundleID
        stateLock.unlock()
    }

    /// Installs the `CGEventTap` on a dedicated `userInteractive` run loop thread and starts optional tap detection.
    @discardableResult
    public func start() -> Bool {
        stateLock.lock()
        let alreadyRunning = (eventTap != nil)
        stateLock.unlock()
        if alreadyRunning { return true }

        let mask =
            (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.leftMouseUp.rawValue) |
            (1 << CGEventType.rightMouseDown.rawValue) |
            (1 << CGEventType.rightMouseUp.rawValue) |
            (1 << CGEventType.otherMouseDown.rawValue) |
            (1 << CGEventType.otherMouseUp.rawValue) |
            (1 << CGEventType.mouseMoved.rawValue) |
            (1 << CGEventType.leftMouseDragged.rawValue) |
            (1 << CGEventType.rightMouseDragged.rawValue) |
            (1 << CGEventType.otherMouseDragged.rawValue) |
            (1 << CGEventType.scrollWheel.rawValue) |
            (1 << CGEventType.keyDown.rawValue)

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: { proxy, type, event, userInfo in
                guard let userInfo else {
                    return Unmanaged.passUnretained(event)
                }
                let engine = Unmanaged<ScrollEngine>.fromOpaque(userInfo).takeUnretainedValue()
                return engine.handleEvent(proxy: proxy, type: type, event: event)
            },
            userInfo: selfPtr
        ) else {
            let cb = callbacks.onTapStatusChanged
            Task { @MainActor in cb(false) }
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)

        stateLock.lock()
        self.eventTap = tap
        self.runLoopSource = source
        stateLock.unlock()

        let box = SendableTapBox(tap: tap, source: source)
        let thread = Thread { [weak self] in
            guard let self, let source = box.source else { return }
            let rl = CFRunLoopGetCurrent()
            self.stateLock.lock()
            self.tapRunLoop = rl
            self.stateLock.unlock()

            CFRunLoopAddSource(rl, source, .commonModes)
            CGEvent.tapEnable(tap: box.tap, enable: true)
            CFRunLoopRun()
        }
        thread.name = "com.scrollcraft.eventtap"
        thread.qualityOfService = .userInteractive

        stateLock.lock()
        self.tapThread = thread
        stateLock.unlock()

        thread.start()

        stateLock.lock()
        let wantsThreeFinger = config.isEnabled && config.autoScrollEnabled && config.threeFingerTapAutoScroll
        stateLock.unlock()
        if wantsThreeFinger {
            startTrackpadTapMonitor()
        }

        let cb = callbacks.onTapStatusChanged
        Task { @MainActor in cb(true) }
        return true
    }

    /// Tears down the event tap, multitouch monitor, run loop thread, and active timers cleanly.
    public func stop() {
        stopTrackpadTapMonitor()

        stateLock.lock()
        let tap = eventTap
        let source = runLoopSource
        let rl = tapRunLoop
        eventTap = nil
        runLoopSource = nil
        tapRunLoop = nil
        tapThread = nil
        stateMachine.reset()
        pressGeneration &+= 1
        holdWorkItem?.cancel()
        holdWorkItem = nil
        stopScrollTimerLocked()
        stopSmoothTimerLocked()
        let wasActive = isActiveScrollUI
        isActiveScrollUI = false
        stateLock.unlock()

        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let rl, let source {
            CFRunLoopRemoveSource(rl, source, .commonModes)
            CFRunLoopStop(rl)
        }

        if wasActive {
            let deact = callbacks.onDeactivated
            Task { @MainActor in deact() }
        }
        let statusCb = callbacks.onTapStatusChanged
        Task { @MainActor in statusCb(false) }
    }

    /// Central `CGEventTap` callback routing pointer, scroll wheel, button, and Escape key events.
    private func handleEvent(
        proxy: CGEventTapProxy,
        type: CGEventType,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        // Re-enable the event tap immediately if macOS temporarily disabled it under load.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            stateLock.lock()
            let tap = eventTap
            stateLock.unlock()
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        // Ignore ScrollCraft's own synthetic scroll/click events to avoid feedback loops.
        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticTag {
            return Unmanaged.passUnretained(event)
        }

        switch type {
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            return handlePointerMove(event: event)

        case .scrollWheel:
            return handleScrollWheel(event: event)

        case .otherMouseDown:
            if event.getIntegerValueField(.mouseEventButtonNumber) == 2 {
                return handleMiddleButtonDown(event: event)
            }
            return handleNonMiddleDown(event: event, buttonNumber: event.getIntegerValueField(.mouseEventButtonNumber))

        case .otherMouseUp:
            if event.getIntegerValueField(.mouseEventButtonNumber) == 2 {
                return handleMiddleButtonUp(event: event)
            }
            return handleNonMiddleUp(event: event, buttonNumber: event.getIntegerValueField(.mouseEventButtonNumber))

        case .leftMouseDown:
            return handleNonMiddleDown(event: event, buttonNumber: 0)

        case .leftMouseUp:
            return handleNonMiddleUp(event: event, buttonNumber: 0)

        case .rightMouseDown:
            return handleNonMiddleDown(event: event, buttonNumber: 1)

        case .rightMouseUp:
            return handleNonMiddleUp(event: event, buttonNumber: 1)

        case .keyDown:
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            if keyCode == 53 { // Escape
                return handleEscapeKey(event: event)
            }
            return Unmanaged.passUnretained(event)

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    /// Updates pointer coordinates during active/pending auto-scroll and promotes drag gestures into `.holdActive`.
    private func handlePointerMove(event: CGEvent) -> Unmanaged<CGEvent>? {
        let point = event.location
        var newlyActivatedAnchor: CGPoint?
        var verticalOnly = false

        stateLock.lock()
        lastPointerPoint = point
        let wasScrolling = stateMachine.state.isScrollingActive
        let currentConfig = config
        stateMachine.handleMouseMove(at: point, config: currentConfig)
        let isScrollingNow = stateMachine.state.isScrollingActive

        if !wasScrolling && isScrollingNow, let anchor = stateMachine.state.anchorPoint {
            pressGeneration &+= 1
            holdWorkItem?.cancel()
            holdWorkItem = nil
            verticalOnly = (currentConfig.scrollAxes == .verticalOnly)
            newlyActivatedAnchor = anchor
            isActiveScrollUI = true
            startScrollTimerLocked()
        }
        stateLock.unlock()

        if let anchor = newlyActivatedAnchor {
            let showReticle = currentConfig.showReticle
            let cb = callbacks.onActivated
            if showReticle {
                Task { @MainActor in cb(anchor, verticalOnly) }
            }
        }

        return Unmanaged.passUnretained(event)
    }

    /// Handles middle mouse button presses: exits sticky mode, starts hold/pending auto-scroll, or kicks off AX link detection.
    private func handleMiddleButtonDown(event: CGEvent) -> Unmanaged<CGEvent>? {
        let point = event.location
        let nowMs = DispatchTime.now().uptimeNanoseconds / 1_000_000

        stateLock.lock()
        lastPointerPoint = point
        let currentConfig = config
        guard currentConfig.isEnabled && currentConfig.autoScrollEnabled else {
            stateLock.unlock()
            return Unmanaged.passUnretained(event)
        }
        let isExcluded = frontmostBundleID.map { currentConfig.excludedBundleIDs.contains($0) } ?? false
        let wasScrolling = stateMachine.state.isScrollingActive

        let action = stateMachine.handleMiddleDown(
            at: point,
            nowMs: nowMs,
            config: currentConfig,
            isAppExcluded: isExcluded
        )

        var shouldDeactivateUI = false
        var shouldActivateHoldUI: (CGPoint, Bool)? = nil
        var scheduleHoldGen: UInt64? = nil
        var axGroupToSignal: DispatchGroup? = nil

        if wasScrolling && !stateMachine.state.isScrollingActive {
            pressGeneration &+= 1
            holdWorkItem?.cancel()
            holdWorkItem = nil
            stopScrollTimerLocked()
            shouldDeactivateUI = isActiveScrollUI
            isActiveScrollUI = false
        } else if case .holdActive(let anchor, _) = stateMachine.state {
            isActiveScrollUI = true
            startScrollTimerLocked()
            shouldActivateHoldUI = (anchor, currentConfig.scrollAxes == .verticalOnly)
        } else if case .pendingMiddlePress = stateMachine.state {
            pressGeneration &+= 1
            let gen = pressGeneration
            if currentConfig.triggerMode == .both || currentConfig.triggerMode == .holdOnly {
                scheduleHoldGen = gen
            }
            if currentConfig.smartPassthrough {
                let group = DispatchGroup()
                group.enter()
                pendingAXGroup = group
                axGroupToSignal = group
            } else {
                pendingAXGroup = nil
            }
        }
        stateLock.unlock()

        if shouldDeactivateUI {
            let cb = callbacks.onDeactivated
            Task { @MainActor in cb() }
        }
        if let (anchor, verticalOnly) = shouldActivateHoldUI, currentConfig.showReticle {
            let cb = callbacks.onActivated
            Task { @MainActor in cb(anchor, verticalOnly) }
        }

        if let group = axGroupToSignal {
            let gen = pressGeneration
            let excluded = currentConfig.excludedBundleIDs
            axQueue.async { [weak self] in
                let isTarget = AccessibilityInspector.isPassthroughTarget(
                    at: point,
                    excludedBundleIDs: excluded
                )
                if let self {
                    self.stateLock.lock()
                    if self.pressGeneration == gen {
                        self.stateMachine.updatePendingPassthrough(isTarget)
                    }
                    self.stateLock.unlock()
                }
                group.leave()
            }
        }

        if let gen = scheduleHoldGen {
            let delayMs = max(50, Int(currentConfig.holdThresholdMs))
            let work = DispatchWorkItem { [weak self] in
                self?.handleHoldTimerFired(generation: gen)
            }
            stateLock.lock()
            if pressGeneration == gen {
                holdWorkItem?.cancel()
                holdWorkItem = work
                timerQueue.asyncAfter(deadline: .now() + .milliseconds(delayMs), execute: work)
            }
            stateLock.unlock()
        }

        switch action {
        case .passThrough:
            return Unmanaged.passUnretained(event)
        case .consume, .consumeAndReplayMiddleClick:
            return nil
        }
    }

    /// Handles middle mouse button releases: finalizes hold/sticky mode or replays passthrough middle-clicks.
    private func handleMiddleButtonUp(event: CGEvent) -> Unmanaged<CGEvent>? {
        // Wait briefly for the background AX link/tab check if still in progress (never > 25ms)
        stateLock.lock()
        let group = pendingAXGroup
        pendingAXGroup = nil
        stateLock.unlock()

        if let group {
            _ = group.wait(timeout: .now() + .milliseconds(25))
        }

        let point = event.location
        let nowMs = DispatchTime.now().uptimeNanoseconds / 1_000_000

        stateLock.lock()
        lastPointerPoint = point
        let currentConfig = config
        let wasScrolling = stateMachine.state.isScrollingActive
        pressGeneration &+= 1
        holdWorkItem?.cancel()
        holdWorkItem = nil

        let action = stateMachine.handleMiddleUp(at: point, nowMs: nowMs, config: currentConfig)
        let isScrollingNow = stateMachine.state.isScrollingActive

        var activateAnchor: (CGPoint, Bool)? = nil
        var shouldDeactivateUI = false

        if !wasScrolling && isScrollingNow, let anchor = stateMachine.state.anchorPoint {
            isActiveScrollUI = true
            startScrollTimerLocked()
            activateAnchor = (anchor, currentConfig.scrollAxes == .verticalOnly)
        } else if wasScrolling && !isScrollingNow {
            stopScrollTimerLocked()
            shouldDeactivateUI = isActiveScrollUI
            isActiveScrollUI = false
        }
        stateLock.unlock()

        if let (anchor, verticalOnly) = activateAnchor, currentConfig.showReticle {
            let cb = callbacks.onActivated
            Task { @MainActor in cb(anchor, verticalOnly) }
        }
        if shouldDeactivateUI {
            let cb = callbacks.onDeactivated
            Task { @MainActor in cb() }
        }

        switch action {
        case .passThrough:
            return Unmanaged.passUnretained(event)
        case .consume:
            return nil
        case .consumeAndReplayMiddleClick(let replayPoint):
            timerQueue.async { [weak self] in
                self?.postSyntheticMiddleClick(at: replayPoint)
            }
            return nil
        }
    }

    /// Activates `.holdActive` auto-scroll if the middle button remains held past `holdThresholdMs`.
    private func handleHoldTimerFired(generation: UInt64) {
        var activateAnchor: (CGPoint, Bool)? = nil
        var showReticle = true

        stateLock.lock()
        guard generation == pressGeneration else {
            stateLock.unlock()
            return
        }
        let currentConfig = config
        showReticle = currentConfig.showReticle
        if stateMachine.handleHoldTimerFired(currentPoint: lastPointerPoint, config: currentConfig),
           let anchor = stateMachine.state.anchorPoint {
            isActiveScrollUI = true
            startScrollTimerLocked()
            activateAnchor = (anchor, currentConfig.scrollAxes == .verticalOnly)
        }
        stateLock.unlock()

        if let (anchor, verticalOnly) = activateAnchor, showReticle {
            let cb = callbacks.onActivated
            Task { @MainActor in cb(anchor, verticalOnly) }
        }
    }

    /// Cancels active auto-scroll on left or right mouse button presses.
    private func handleNonMiddleDown(event: CGEvent, buttonNumber: Int64) -> Unmanaged<CGEvent>? {
        stateLock.lock()
        let wasScrolling = stateMachine.state.isScrollingActive
        let action = stateMachine.handleNonMiddleMouseDown(buttonNumber: buttonNumber)
        var shouldDeactivate = false
        if wasScrolling && !stateMachine.state.isScrollingActive {
            pressGeneration &+= 1
            holdWorkItem?.cancel()
            holdWorkItem = nil
            stopScrollTimerLocked()
            shouldDeactivate = isActiveScrollUI
            isActiveScrollUI = false
        }
        stateLock.unlock()

        if shouldDeactivate {
            let cb = callbacks.onDeactivated
            Task { @MainActor in cb() }
        }

        return action == .passThrough ? Unmanaged.passUnretained(event) : nil
    }

    /// Absorbs the matching release event of a click that cancelled auto-scroll.
    private func handleNonMiddleUp(event: CGEvent, buttonNumber: Int64) -> Unmanaged<CGEvent>? {
        stateLock.lock()
        let action = stateMachine.handleNonMiddleMouseUp(buttonNumber: buttonNumber)
        stateLock.unlock()
        return action == .passThrough ? Unmanaged.passUnretained(event) : nil
    }

    /// Cancels any active or pending auto-scroll session when Escape is pressed.
    private func handleEscapeKey(event: CGEvent) -> Unmanaged<CGEvent>? {
        stateLock.lock()
        let wasActive = stateMachine.state != .idle
        let action = stateMachine.handleEscapeKeyDown()
        var shouldDeactivate = false
        if wasActive {
            pressGeneration &+= 1
            holdWorkItem?.cancel()
            holdWorkItem = nil
            stopScrollTimerLocked()
            shouldDeactivate = isActiveScrollUI
            isActiveScrollUI = false
        }
        stateLock.unlock()

        if shouldDeactivate {
            let cb = callbacks.onDeactivated
            Task { @MainActor in cb() }
        }

        return action == .passThrough ? Unmanaged.passUnretained(event) : nil
    }

    /// Schedules the 120 Hz GCD timer driving continuous auto-scroll emission (`stateLock` held).
    private func startScrollTimerLocked() {
        stopScrollTimerLocked()
        accumX = 0
        accumY = 0
        lastTickNs = DispatchTime.now().uptimeNanoseconds
        lastReportedDirection = .idle

        let timer = DispatchSource.makeTimerSource(queue: timerQueue)
        timer.schedule(
            deadline: .now() + .nanoseconds(8_333_333),
            repeating: .nanoseconds(8_333_333),
            leeway: .nanoseconds(500_000)
        )
        timer.setEventHandler { [weak self] in
            self?.scrollTick()
        }
        scrollTimer = timer
        timer.resume()
    }

    /// Cancels the 120 Hz auto-scroll timer and zeroes pixel remainder accumulators (`stateLock` held).
    private func stopScrollTimerLocked() {
        scrollTimer?.cancel()
        scrollTimer = nil
        accumX = 0
        accumY = 0
        lastTickNs = 0
        lastReportedDirection = .idle
    }

    /// Intercepts `.scrollWheel` events to apply per-device direction overrides, smooth interpolation,
    /// speed scaling, and Chromium's `isDirectionInvertedFromDevice` trackpad swipe flag.
    private func handleScrollWheel(event: CGEvent) -> Unmanaged<CGEvent>? {
        stateLock.lock()
        let cfg = config
        stateLock.unlock()

        guard cfg.isEnabled && cfg.perDeviceScrollEnabled else {
            return Unmanaged.passUnretained(event)
        }

        let isContinuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
        let scrollPhase = event.getIntegerValueField(.scrollWheelEventScrollPhase)
        let momentumPhase = event.getIntegerValueField(.scrollWheelEventMomentumPhase)
        let hasPhase = (scrollPhase != 0 || momentumPhase != 0)

        let nowNs = DispatchTime.now().uptimeNanoseconds
        let resolved = hidTracker.resolveDevice(isContinuous: isContinuous, hasPhase: hasPhase, nowNs: nowNs)

        let profile: DeviceScrollProfile
        if let deviceID = resolved.deviceID, let saved = cfg.deviceProfiles[deviceID] {
            profile = saved
        } else if let deviceID = resolved.deviceID {
            profile = DeviceScrollProfile(
                id: deviceID,
                deviceName: resolved.kind.displayName,
                kind: resolved.kind,
                verticalDirection: resolved.kind == .trackpad ? .natural : .classic,
                horizontalDirection: resolved.kind == .trackpad ? .natural : .system
            )
        } else {
            profile = (resolved.kind == .trackpad) ? cfg.trackpadFallbackProfile : cfg.mouseFallbackProfile
        }

        let flipY = ScrollDirectionMath.shouldFlip(
            mode: profile.verticalDirection,
            systemNatural: cfg.systemNaturalScrolling
        )
        let flipX = ScrollDirectionMath.shouldFlip(
            mode: profile.horizontalDirection,
            systemNatural: cfg.systemNaturalScrolling
        )
        let speed = profile.speedMultiplier
        let directionInverted = ScrollDirectionMath.directionInvertedValue(for: profile)

        if profile.smoothScrolling && !isContinuous && !hasPhase {
            let deltaY = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
            let deltaX = event.getIntegerValueField(.scrollWheelEventDeltaAxis2)
            if deltaY != 0 || deltaX != 0 {
                let pixelsPerNotch = 36.0 * min(max(speed, 0.1), 5.0)
                let addY = Double(deltaY) * (flipY ? -1.0 : 1.0) * pixelsPerNotch
                let addX = Double(deltaX) * (flipX ? -1.0 : 1.0) * pixelsPerNotch
                enqueueSmoothScroll(dx: addX, dy: addY)
                return nil
            }
        }

        if !flipY && !flipX && abs(speed - 1.0) < 0.001 {
            if let directionInverted {
                event.setIntegerValueField(ScrollDirectionMath.directionInvertedField, value: directionInverted)
            }
            return Unmanaged.passUnretained(event)
        }

        let raw = ScrollDeltaValues(
            deltaY: event.getIntegerValueField(.scrollWheelEventDeltaAxis1),
            deltaX: event.getIntegerValueField(.scrollWheelEventDeltaAxis2),
            fixedY: event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1),
            fixedX: event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2),
            pointY: event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1),
            pointX: event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2),
            accelY: event.getDoubleValueField(.scrollWheelEventAcceleratedDeltaAxis1),
            accelX: event.getDoubleValueField(.scrollWheelEventAcceleratedDeltaAxis2),
            rawY: event.getDoubleValueField(.scrollWheelEventRawDeltaAxis1),
            rawX: event.getDoubleValueField(.scrollWheelEventRawDeltaAxis2)
        )
        let out = raw.transformed(flipY: flipY, flipX: flipX, speed: speed)

        // Write integer DeltaAxis before FixedPt/PointDelta so CoreGraphics preserves fine deltas.
        event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: out.deltaY)
        event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: out.deltaX)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: out.fixedY)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: out.fixedX)
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: out.pointY)
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: out.pointX)
        event.setDoubleValueField(.scrollWheelEventAcceleratedDeltaAxis1, value: out.accelY)
        event.setDoubleValueField(.scrollWheelEventAcceleratedDeltaAxis2, value: out.accelX)
        event.setDoubleValueField(.scrollWheelEventRawDeltaAxis1, value: out.rawY)
        event.setDoubleValueField(.scrollWheelEventRawDeltaAxis2, value: out.rawX)
        if let directionInverted {
            event.setIntegerValueField(ScrollDirectionMath.directionInvertedField, value: directionInverted)
        }

        return Unmanaged.passUnretained(event)
    }

    /// Accumulates smooth-scroll pixel deltas and starts the 120 Hz interpolation timer if idle.
    private func enqueueSmoothScroll(dx: Double, dy: Double) {
        stateLock.lock()
        smoothAccumX += dx
        smoothAccumY += dy
        ensureSmoothTimerLocked()
        stateLock.unlock()
    }

    /// Starts the 120 Hz smooth wheel interpolation timer when not already running (`stateLock` held).
    private func ensureSmoothTimerLocked() {
        guard smoothTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: timerQueue)
        timer.schedule(
            deadline: .now() + .nanoseconds(8_333_333),
            repeating: .nanoseconds(8_333_333),
            leeway: .nanoseconds(500_000)
        )
        timer.setEventHandler { [weak self] in
            self?.smoothTick()
        }
        smoothTimer = timer
        timer.resume()
    }

    /// Stops the smooth wheel interpolation timer and clears remaining pixels (`stateLock` held).
    private func stopSmoothTimerLocked() {
        smoothTimer?.cancel()
        smoothTimer = nil
        smoothAccumX = 0
        smoothAccumY = 0
    }

    /// Exponentially eases queued notched mouse wheel deltas into smooth 120 Hz pixel scroll events.
    private func smoothTick() {
        stateLock.lock()
        let remX = smoothAccumX
        let remY = smoothAccumY
        if abs(remX) < 0.25 && abs(remY) < 0.25 {
            stopSmoothTimerLocked()
            stateLock.unlock()
            return
        }

        let factor = 0.26
        var stepX = Int32((remX * factor).rounded())
        var stepY = Int32((remY * factor).rounded())
        if stepX == 0 && abs(remX) >= 0.25 {
            stepX = remX > 0 ? 1 : -1
        }
        if stepY == 0 && abs(remY) >= 0.25 {
            stepY = remY > 0 ? 1 : -1
        }

        smoothAccumX -= Double(stepX)
        smoothAccumY -= Double(stepY)
        stateLock.unlock()

        if stepX != 0 || stepY != 0 {
            if let scrollEvent = CGEvent(
                scrollWheelEvent2Source: eventSource,
                units: .pixel,
                wheelCount: 2,
                wheel1: stepY,
                wheel2: stepX,
                wheel3: 0
            ) {
                scrollEvent.setIntegerValueField(.eventSourceUserData, value: Self.syntheticTag)
                scrollEvent.post(tap: .cgSessionEventTap)
            }
        }
    }

    /// Samples displacement from the anchor every 120 Hz tick, updates reticle arrows, and posts pixel scroll events.
    private func scrollTick() {
        let nowNs = DispatchTime.now().uptimeNanoseconds

        stateLock.lock()
        guard let anchor = stateMachine.state.anchorPoint,
              let current = stateMachine.state.currentPoint,
              stateMachine.state.isScrollingActive else {
            stateLock.unlock()
            return
        }

        let dt: Double
        if lastTickNs == 0 {
            dt = 1.0 / 120.0
        } else {
            dt = min(0.05, Double(nowNs &- lastTickNs) / 1_000_000_000.0)
        }
        lastTickNs = nowNs

        let cfg = config
        let dx = Double(current.x - anchor.x)
        let dy = Double(current.y - anchor.y)
        let verticalOnly = (cfg.scrollAxes == .verticalOnly)

        let velocity = ScrollMath.computeVelocity(
            dx: dx,
            dy: dy,
            deadzone: cfg.deadzoneRadius,
            speedMultiplier: cfg.speedMultiplier,
            exponent: cfg.accelerationExponent,
            verticalOnly: verticalOnly
        )

        var directionToUpdate: ReticleDirection? = nil
        if velocity.direction != lastReportedDirection {
            lastReportedDirection = velocity.direction
            directionToUpdate = velocity.direction
        }

        accumX += velocity.vx * dt
        accumY += velocity.vy * dt

        let stepX = Int32(accumX.rounded(.towardZero))
        let stepY = Int32(accumY.rounded(.towardZero))
        accumX -= Double(stepX)
        accumY -= Double(stepY)
        stateLock.unlock()

        if let dir = directionToUpdate, cfg.showReticle {
            let cb = callbacks.onDirectionChanged
            Task { @MainActor in cb(dir, verticalOnly) }
        }

        if stepX != 0 || stepY != 0 {
            let sign: Int32 = cfg.reverseDirection ? 1 : -1
            let wheelY = stepY * sign
            let wheelX = stepX * sign

            if let scrollEvent = CGEvent(
                scrollWheelEvent2Source: eventSource,
                units: .pixel,
                wheelCount: 2,
                wheel1: wheelY,
                wheel2: wheelX,
                wheel3: 0
            ) {
                scrollEvent.setIntegerValueField(.eventSourceUserData, value: Self.syntheticTag)
                scrollEvent.post(tap: .cgSessionEventTap)
            }
        }
    }

    /// Toggles sticky auto-scroll mode at the current cursor location when a 3-finger trackpad tap occurs.
    public func triggerThreeFingerTap() {
        let cursor = CGEvent(source: nil)?.location

        var activateAnchor: (CGPoint, Bool)? = nil
        var shouldDeactivateUI = false

        stateLock.lock()
        let currentConfig = config
        guard currentConfig.isEnabled, currentConfig.autoScrollEnabled, currentConfig.threeFingerTapAutoScroll else {
            stateLock.unlock()
            return
        }

        let point = cursor ?? lastPointerPoint
        lastPointerPoint = point
        let isExcluded = frontmostBundleID.map { currentConfig.excludedBundleIDs.contains($0) } ?? false
        let wasScrolling = stateMachine.state.isScrollingActive
        let isNowActive = stateMachine.handleExternalToggle(
            at: point,
            config: currentConfig,
            isAppExcluded: isExcluded
        )

        if !wasScrolling && isNowActive, let anchor = stateMachine.state.anchorPoint {
            pressGeneration &+= 1
            holdWorkItem?.cancel()
            holdWorkItem = nil
            isActiveScrollUI = true
            startScrollTimerLocked()
            if currentConfig.showReticle {
                activateAnchor = (anchor, currentConfig.scrollAxes == .verticalOnly)
            }
        } else if wasScrolling && !isNowActive {
            pressGeneration &+= 1
            holdWorkItem?.cancel()
            holdWorkItem = nil
            stopScrollTimerLocked()
            shouldDeactivateUI = isActiveScrollUI
            isActiveScrollUI = false
        }
        stateLock.unlock()

        if let (anchor, verticalOnly) = activateAnchor {
            let cb = callbacks.onActivated
            Task { @MainActor in cb(anchor, verticalOnly) }
        }
        if shouldDeactivateUI {
            let cb = callbacks.onDeactivated
            Task { @MainActor in cb() }
        }
    }

    /// Lazily instantiates and starts `TrackpadTapMonitor` when 3-finger tap auto-scroll is enabled.
    private func startTrackpadTapMonitor() {
        stateLock.lock()
        if tapMonitor != nil {
            stateLock.unlock()
            return
        }
        let monitor = TrackpadTapMonitor { [weak self] in
            self?.triggerThreeFingerTap()
        }
        tapMonitor = monitor
        stateLock.unlock()

        _ = monitor.start()
    }

    /// Stops `TrackpadTapMonitor` and releases multitouch callbacks.
    private func stopTrackpadTapMonitor() {
        stateLock.lock()
        let monitor = tapMonitor
        tapMonitor = nil
        stateLock.unlock()
        monitor?.stop()
    }

    /// Synthesizes a clean tagged middle-click press+release pair at `point` for link/tab passthrough.
    private func postSyntheticMiddleClick(at point: CGPoint) {
        guard let down = CGEvent(
            mouseEventSource: eventSource,
            mouseType: .otherMouseDown,
            mouseCursorPosition: point,
            mouseButton: .center
        ),
        let up = CGEvent(
            mouseEventSource: eventSource,
            mouseType: .otherMouseUp,
            mouseCursorPosition: point,
            mouseButton: .center
        ) else {
            return
        }

        down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticTag)
        up.setIntegerValueField(.eventSourceUserData, value: Self.syntheticTag)
        down.post(tap: .cgSessionEventTap)
        up.post(tap: .cgSessionEventTap)
    }
}

/// `@unchecked Sendable` wrapper transferring `CGEventTap` Mach port and run-loop source to `tapThread`.
private struct SendableTapBox: @unchecked Sendable {
    let tap: CFMachPort
    let source: CFRunLoopSource?
}
