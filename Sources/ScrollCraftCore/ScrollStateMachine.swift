import CoreGraphics
import Foundation

public enum ScrollModeState: Equatable, Sendable {
    case idle
    case pendingMiddlePress(anchor: CGPoint, pressTimeMs: UInt64, isPassthroughTarget: Bool)
    case holdActive(anchor: CGPoint, current: CGPoint)
    case stickyActive(anchor: CGPoint, current: CGPoint)

    public var isScrollingActive: Bool {
        switch self {
        case .holdActive, .stickyActive:
            return true
        case .idle, .pendingMiddlePress:
            return false
        }
    }

    public var anchorPoint: CGPoint? {
        switch self {
        case .idle:
            return nil
        case .pendingMiddlePress(let anchor, _, _),
             .holdActive(let anchor, _),
             .stickyActive(let anchor, _):
            return anchor
        }
    }

    public var currentPoint: CGPoint? {
        switch self {
        case .idle, .pendingMiddlePress:
            return nil
        case .holdActive(_, let current),
             .stickyActive(_, let current):
            return current
        }
    }
}

public enum StateAction: Equatable, Sendable {
    case passThrough
    case consume
    case consumeAndReplayMiddleClick(at: CGPoint)
}

public final class ScrollStateMachine {
    public private(set) var state: ScrollModeState = .idle
    private var suppressedMouseUpButton: Int64?

    public init() {}

    public func reset() {
        state = .idle
        suppressedMouseUpButton = nil
    }

    public func updatePendingPassthrough(_ isPassthrough: Bool) {
        if case .pendingMiddlePress(let anchor, let pressTimeMs, _) = state {
            state = .pendingMiddlePress(
                anchor: anchor,
                pressTimeMs: pressTimeMs,
                isPassthroughTarget: isPassthrough
            )
        }
    }

    public func handleMiddleDown(
        at point: CGPoint,
        nowMs: UInt64,
        config: EngineConfig,
        isAppExcluded: Bool
    ) -> StateAction {
        guard config.isEnabled, !isAppExcluded else {
            if state.isScrollingActive {
                state = .idle
            }
            return .passThrough
        }

        switch state {
        case .stickyActive:
            state = .idle
            suppressedMouseUpButton = 2
            return .consume

        case .holdActive, .pendingMiddlePress:
            state = .idle
            return .consume

        case .idle:
            if config.triggerMode == .holdOnly && !config.smartPassthrough {
                state = .holdActive(anchor: point, current: point)
                return .consume
            }
            state = .pendingMiddlePress(
                anchor: point,
                pressTimeMs: nowMs,
                isPassthroughTarget: false
            )
            return .consume
        }
    }

    public func handleMiddleUp(
        at point: CGPoint,
        nowMs: UInt64,
        config: EngineConfig
    ) -> StateAction {
        if suppressedMouseUpButton == 2 {
            suppressedMouseUpButton = nil
            return .consume
        }

        switch state {
        case .idle:
            return .passThrough

        case .holdActive:
            state = .idle
            return .consume

        case .stickyActive:
            return .consume

        case .pendingMiddlePress(let anchor, let pressTimeMs, let isPassthroughTarget):
            let elapsedMs = nowMs >= pressTimeMs ? (nowMs - pressTimeMs) : 0
            let dist = hypot(point.x - anchor.x, point.y - anchor.y)

            switch config.triggerMode {
            case .holdOnly:
                state = .idle
                if config.smartPassthrough && elapsedMs < UInt64(config.holdThresholdMs) && dist <= config.deadzoneRadius {
                    return .consumeAndReplayMiddleClick(at: anchor)
                }
                return .consume

            case .toggleOnly:
                if config.smartPassthrough && isPassthroughTarget && dist <= config.deadzoneRadius {
                    state = .idle
                    return .consumeAndReplayMiddleClick(at: anchor)
                }
                state = .stickyActive(anchor: anchor, current: point)
                return .consume

            case .both:
                if config.smartPassthrough && isPassthroughTarget && dist <= config.deadzoneRadius {
                    state = .idle
                    return .consumeAndReplayMiddleClick(at: anchor)
                }
                if elapsedMs < UInt64(config.holdThresholdMs) && dist <= config.deadzoneRadius {
                    state = .stickyActive(anchor: anchor, current: point)
                } else {
                    state = .idle
                }
                return .consume
            }
        }
    }

    public func handleHoldTimerFired(currentPoint: CGPoint, config: EngineConfig) -> Bool {
        guard config.isEnabled else {
            state = .idle
            return false
        }

        switch state {
        case .pendingMiddlePress(let anchor, _, _):
            if config.triggerMode == .both || config.triggerMode == .holdOnly {
                state = .holdActive(anchor: anchor, current: currentPoint)
                return true
            }
            return false
        default:
            return false
        }
    }

    public func handleMouseMove(at point: CGPoint, config: EngineConfig) {
        switch state {
        case .idle:
            return

        case .pendingMiddlePress(let anchor, _, _):
            guard config.triggerMode == .both || config.triggerMode == .holdOnly else {
                return
            }
            let dist = hypot(point.x - anchor.x, point.y - anchor.y)
            if dist > config.deadzoneRadius {
                state = .holdActive(anchor: anchor, current: point)
            }

        case .holdActive(let anchor, _):
            state = .holdActive(anchor: anchor, current: point)

        case .stickyActive(let anchor, _):
            state = .stickyActive(anchor: anchor, current: point)
        }
    }

    public func handleNonMiddleMouseDown(buttonNumber: Int64) -> StateAction {
        switch state {
        case .stickyActive:
            state = .idle
            suppressedMouseUpButton = buttonNumber
            return .consume
        case .holdActive:
            state = .idle
            suppressedMouseUpButton = buttonNumber
            return .consume
        case .idle, .pendingMiddlePress:
            return .passThrough
        }
    }

    public func handleNonMiddleMouseUp(buttonNumber: Int64) -> StateAction {
        if suppressedMouseUpButton == buttonNumber {
            suppressedMouseUpButton = nil
            return .consume
        }
        return .passThrough
    }

    public func handleEscapeKeyDown() -> StateAction {
        switch state {
        case .stickyActive, .holdActive, .pendingMiddlePress:
            state = .idle
            return .consume
        case .idle:
            return .passThrough
        }
    }

    /// Toggles sticky auto-scroll mode from a non-mouse trigger (such as a 3-finger trackpad tap).
    /// Returns `true` if sticky auto-scroll became active, `false` if deactivated or ignored.
    @discardableResult
    public func handleExternalToggle(
        at point: CGPoint,
        config: EngineConfig,
        isAppExcluded: Bool
    ) -> Bool {
        if state.isScrollingActive || state != .idle {
            state = .idle
            return false
        }
        guard config.isEnabled, config.autoScrollEnabled, !isAppExcluded else {
            return false
        }
        state = .stickyActive(anchor: point, current: point)
        return true
    }
}
