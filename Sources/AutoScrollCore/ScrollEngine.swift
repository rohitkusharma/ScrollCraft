import AppKit
import CoreGraphics
import Foundation

public struct EngineCallbacks: Sendable {
    public var onActivated: @MainActor @Sendable (CGPoint, Bool) -> Void
    public var onDirectionChanged: @MainActor @Sendable (ReticleDirection, Bool) -> Void
    public var onDeactivated: @MainActor @Sendable () -> Void
    public var onTapStatusChanged: @MainActor @Sendable (Bool) -> Void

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

public final class ScrollEngine: @unchecked Sendable {
    private static let syntheticTag: Int64 = 0x41534352 // "ASCR"

    private let stateLock = NSLock()
    private let stateMachine = ScrollStateMachine()
    private var config: EngineConfig
    private let callbacks: EngineCallbacks

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var tapRunLoop: CFRunLoop?
    private var tapThread: Thread?

    private let timerQueue = DispatchQueue(label: "com.autoscroll.timer", qos: .userInteractive)
    private let axQueue = DispatchQueue(label: "com.autoscroll.ax", qos: .userInteractive)
    private let eventSource = CGEventSource(stateID: .hidSystemState)

    private var scrollTimer: DispatchSourceTimer?
    private var holdWorkItem: DispatchWorkItem?
    private var pendingAXGroup: DispatchGroup?
    private var pressGeneration: UInt64 = 0

    private var accumX: Double = 0
    private var accumY: Double = 0
    private var lastTickNs: UInt64 = 0
    private var lastPointerPoint: CGPoint = .zero
    private var lastReportedDirection: ReticleDirection = .idle
    private var frontmostBundleID: String?
    private var isActiveScrollUI = false

    public init(config: EngineConfig, callbacks: EngineCallbacks) {
        self.config = config
        self.callbacks = callbacks
    }

    public func updateConfig(_ newConfig: EngineConfig) {
        var shouldDeactivate = false
        stateLock.lock()
        self.config = newConfig
        if !newConfig.isEnabled && stateMachine.state != .idle {
            stateMachine.reset()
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
    }

    public func updateFrontmostBundleID(_ bundleID: String?) {
        stateLock.lock()
        frontmostBundleID = bundleID
        stateLock.unlock()
    }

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
        thread.name = "com.autoscroll.eventtap"
        thread.qualityOfService = .userInteractive

        stateLock.lock()
        self.tapThread = thread
        stateLock.unlock()

        thread.start()

        let cb = callbacks.onTapStatusChanged
        Task { @MainActor in cb(true) }
        return true
    }

    public func stop() {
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

    private func handleEvent(
        proxy: CGEventTapProxy,
        type: CGEventType,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            stateLock.lock()
            let tap = eventTap
            stateLock.unlock()
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticTag {
            return Unmanaged.passUnretained(event)
        }

        switch type {
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            return handlePointerMove(event: event)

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

    private func handleMiddleButtonDown(event: CGEvent) -> Unmanaged<CGEvent>? {
        let point = event.location
        let nowMs = DispatchTime.now().uptimeNanoseconds / 1_000_000

        stateLock.lock()
        lastPointerPoint = point
        let currentConfig = config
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

    private func handleNonMiddleUp(event: CGEvent, buttonNumber: Int64) -> Unmanaged<CGEvent>? {
        stateLock.lock()
        let action = stateMachine.handleNonMiddleMouseUp(buttonNumber: buttonNumber)
        stateLock.unlock()
        return action == .passThrough ? Unmanaged.passUnretained(event) : nil
    }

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

    private func stopScrollTimerLocked() {
        scrollTimer?.cancel()
        scrollTimer = nil
        accumX = 0
        accumY = 0
        lastTickNs = 0
        lastReportedDirection = .idle
    }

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

private struct SendableTapBox: @unchecked Sendable {
    let tap: CFMachPort
    let source: CFRunLoopSource?
}
