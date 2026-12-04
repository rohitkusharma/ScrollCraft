// File: ScrollStateMachine.swift (Module: ScrollCraftCore)
// Pure state machine governing middle-click auto-scroll triggers (click-to-toggle, hold-to-scroll,
// smart link/tab passthrough, external 3-finger tap toggle, and clean cancellation).

import CoreGraphics
import Foundation

/// Active lifecycle state of the middle-click / 3-finger tap auto-scroll interaction.
public enum ScrollModeState: Equatable, Sendable {
    case idle
    case pendingMiddlePress(anchor: CGPoint, pressTimeMs: UInt64, isPassthroughTarget: Bool)
    case holdActive(anchor: CGPoint, current: CGPoint)
    case stickyActive(anchor: CGPoint, current: CGPoint)

    /// Returns `true` while auto-scroll timer should emit continuous scroll events.
    public var isScrollingActive: Bool {
        switch self {
        case .holdActive, .stickyActive:
            return true
        case .idle, .pendingMiddlePress:
            return false
        }
    }

    /// Anchor coordinate where auto-scroll was initiated, if not `.idle`.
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

    /// Most recent pointer coordinate during `.holdActive` or `.stickyActive`.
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

/// Decision returned to the CoreGraphics event tap for a mouse or key event.
public enum StateAction: Equatable, Sendable {
    case passThrough
    case consume
    case consumeAndReplayMiddleClick(at: CGPoint)
}

/// Deterministic state machine tracking middle-button presses, drag distances, timers, and cancellation.
public final class ScrollStateMachine {
    public private(set) var state: ScrollModeState = .idle
    /// Tracks a mouse button whose press cancelled sticky/hold mode so its matching release is also swallowed.
    private var suppressedMouseUpButton: Int64?

    public init() {}

    /// Resets the state machine back to `.idle` and clears any pending button suppression.
    public func reset() {
        state = .idle
        suppressedMouseUpButton = nil
    }

    /// Updates whether the pending middle-click landed on a link, tab, or passthrough element.
    public func updatePendingPassthrough(_ isPassthrough: Bool) {
        if case .pendingMiddlePress(let anchor, let pressTimeMs, _) = state {
            state = .pendingMiddlePress(
                anchor: anchor,
                pressTimeMs: pressTimeMs,
                isPassthroughTarget: isPassthrough
            )
        }
    }

    /// Handles middle mouse button press events, returning whether to pass through or enter/exit auto-scroll.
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
            // Clicking middle mouse again exits sticky mode and suppresses the matching mouse-up.
            state = .idle
            suppressedMouseUpButton = 2
            return .consume

        case .holdActive, .pendingMiddlePress:
            state = .idle
            return .consume

        case .idle:
            // Fast path when hold-only mode has smart passthrough disabled: activate immediately.
            if config.triggerMode == .holdOnly && !config.smartPassthrough {
                state = .holdActive(anchor: point, current: point)
                return .consume
            }
            // Otherwise stage in `.pendingMiddlePress` until drag/timer/release clarifies intent.
            state = .pendingMiddlePress(
                anchor: point,
                pressTimeMs: nowMs,
                isPassthroughTarget: false
            )
            return .consume
        }
    }

    /// Handles middle mouse button release events, choosing between sticky toggle, passthrough replay, or idle.
    public func handleMiddleUp(
        at point: CGPoint,
        nowMs: UInt64,
        config: EngineConfig
    ) -> StateAction {
        // Absorb the release of a click that already cancelled active auto-scroll.
        if suppressedMouseUpButton == 2 {
            suppressedMouseUpButton = nil
            return .consume
        }

        switch state {
        case .idle:
            return .passThrough

        case .holdActive:
            // Holding stops scrolling immediately upon release.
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
                // Replay quick stationary middle-clicks when smart passthrough is enabled.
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
                // Quick stationary clicks enter sticky mode; slower releases end cleanly.
                if elapsedMs < UInt64(config.holdThresholdMs) && dist <= config.deadzoneRadius {
                    state = .stickyActive(anchor: anchor, current: point)
                } else {
                    state = .idle
                }
                return .consume
            }
        }
    }

    /// Transitions `.pendingMiddlePress` to `.holdActive` once the hold threshold timer expires.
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

    /// Tracks pointer coordinates and promotes `.pendingMiddlePress` to `.holdActive` if dragged past deadzone.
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

    /// Cancels active auto-scroll when left or right mouse buttons are clicked, swallowing the click.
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

    /// Absorbs the release event matching a cancelling non-middle mouse click.
    public func handleNonMiddleMouseUp(buttonNumber: Int64) -> StateAction {
        if suppressedMouseUpButton == buttonNumber {
            suppressedMouseUpButton = nil
            return .consume
        }
        return .passThrough
    }

    /// Cancels active or pending auto-scroll when the user presses Escape.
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
