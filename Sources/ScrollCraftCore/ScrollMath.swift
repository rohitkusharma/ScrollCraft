// File: ScrollMath.swift (Module: ScrollCraftCore)
// Pure mathematical helpers for auto-scroll velocity curves, axis deadzones, direction classification,
// and Quartz-to-Cocoa screen coordinate translation.

import CoreGraphics
import Foundation

/// Eight-way compass direction (plus `.idle`) displayed by the floating origin reticle.
public enum ReticleDirection: Sendable, Equatable {
    case idle
    case up
    case down
    case left
    case right
    case upLeft
    case upRight
    case downLeft
    case downRight
}

/// Instantaneous auto-scroll velocity vector (points/pixels per second) and HUD direction.
public struct ScrollVelocity: Sendable, Equatable {
    public let vx: Double
    public let vy: Double
    public let direction: ReticleDirection

    /// Convenience constant representing zero movement inside the deadzone.
    public static let zero = ScrollVelocity(vx: 0, vy: 0, direction: .idle)
}

/// Stateless auto-scroll kinematics and coordinate-space utilities.
public enum ScrollMath {
    /// Computes continuous scroll velocity in pixels/sec from pointer displacement relative to anchor.
    /// Positive `dx` means pointer moved right; positive `dy` means pointer moved down (Quartz coordinates).
    public static func computeVelocity(
        dx: Double,
        dy: Double,
        deadzone: Double,
        speedMultiplier: Double,
        exponent: Double,
        verticalOnly: Bool,
        maxSpeed: Double = 12_000.0
    ) -> ScrollVelocity {
        // Enforce a sensible minimum deadzone radius so tiny pointer jitter never scrolls.
        let clampedDeadzone = max(2.0, deadzone)
        // Zero out horizontal displacement when configured for vertical-only auto-scroll.
        let effectiveDX = verticalOnly ? 0.0 : dx
        // Measure Euclidean radial distance from the anchor center.
        let radialDistance = hypot(effectiveDX, dy)

        // Stay idle while the pointer remains inside the radial deadzone circle.
        guard radialDistance > clampedDeadzone else {
            return .zero
        }

        // Apply a soft per-axis deadzone so straight vertical or horizontal scrolling
        // does not accidentally drift along the perpendicular axis.
        let axisThreshold = max(clampedDeadzone * 0.65, 8.0)
        let filteredDX = (!verticalOnly && abs(dx) > axisThreshold) ? dx : 0.0
        let filteredDY = (abs(dy) > axisThreshold) ? dy : 0.0

        // Recompute distance along active axes; bail out if neither axis exceeded its threshold.
        let filteredDist = hypot(filteredDX, filteredDY)
        guard filteredDist > 0 else {
            return .zero
        }

        // Subtract deadzone radius so speed ramps smoothly from zero right outside the boundary.
        let effectiveDistance = max(0.0, radialDistance - clampedDeadzone)
        // Combine linear term (fine slow control) and power curve (fast long-document flicking).
        let rawSpeed = speedMultiplier * (effectiveDistance * 2.2 + pow(effectiveDistance, exponent) * 0.45)
        // Clamp against `maxSpeed` to avoid runaway deltas on large multi-monitor setups.
        let speed = min(max(0.0, rawSpeed), maxSpeed)

        // Project scalar speed onto the filtered unit displacement vector.
        let vx = speed * (filteredDX / filteredDist)
        let vy = speed * (filteredDY / filteredDist)

        // Classify directional vector for the reticle arrow highlights.
        let direction = classifyDirection(vx: vx, vy: vy)
        return ScrollVelocity(vx: vx, vy: vy, direction: direction)
    }

    /// Maps velocity signs (`vx`, `vy`) into one of the nine `ReticleDirection` HUD states.
    public static func classifyDirection(vx: Double, vy: Double) -> ReticleDirection {
        // Small epsilon avoids floating-point noise triggering diagonal arrows.
        let eps = 0.001
        let horiz: Int = vx > eps ? 1 : (vx < -eps ? -1 : 0)
        let vert: Int = vy > eps ? 1 : (vy < -eps ? -1 : 0)

        switch (horiz, vert) {
        case (0, -1): return .up
        case (0, 1): return .down
        case (-1, 0): return .left
        case (1, 0): return .right
        case (-1, -1): return .upLeft
        case (1, -1): return .upRight
        case (-1, 1): return .downLeft
        case (1, 1): return .downRight
        default: return .idle
        }
    }

    /// Converts a Quartz global coordinate (top-left primary screen origin, y-down)
    /// to Cocoa screen coordinate (bottom-left primary screen origin, y-up).
    public static func quartzToCocoa(point: CGPoint, primaryScreenHeight: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: primaryScreenHeight - point.y)
    }
}
