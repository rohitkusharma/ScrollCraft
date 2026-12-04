// File: ReticleWindow.swift (Module: ScrollCraftCore)
// Non-activating floating AppKit overlay panel and CoreGraphics vector view rendering
// the auto-scroll origin reticle and live directional arrows.

import AppKit
import CoreGraphics
import Foundation

/// Computed layout metrics scaling the reticle disc, strokes, and outer shadow canvas cleanly.
public struct ReticleMetrics: Sendable, Equatable {
    public let diameter: CGFloat
    public let radius: CGFloat
    public let scale: CGFloat
    public let panelSize: CGFloat

    /// Clamps requested diameter to `[16, 80]` pt and derives proportional scale and panel bounds.
    public static func forDiameter(_ diameter: Double) -> ReticleMetrics {
        let clamped = CGFloat(min(max(diameter, 16.0), 80.0))
        let radius = clamped / 2.0
        let scale = radius / 15.0
        let shadowPadding = ceil(max(10.0, 10.0 * scale))
        let panelSize = ceil(clamped + shadowPadding)
        return ReticleMetrics(
            diameter: clamped,
            radius: radius,
            scale: scale,
            panelSize: panelSize
        )
    }
}

/// Manages the borderless, click-through `NSPanel` displaying the auto-scroll anchor reticle.
@MainActor
public final class ReticleWindowController {
    private let panel: NSPanel
    private let reticleView: ReticleView

    /// Creates an offscreen transparent `NSPanel` visible across all macOS Spaces and full-screen apps.
    public init(reticleSize: Double = 30.0) {
        let metrics = ReticleMetrics.forDiameter(reticleSize)
        let size = metrics.panelSize
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: size, height: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        panel.hidesOnDeactivate = false

        let view = ReticleView(frame: NSRect(x: 0, y: 0, width: size, height: size))
        view.metrics = metrics
        panel.contentView = view

        self.panel = panel
        self.reticleView = view
    }

    /// Updates reticle diameter dynamically, preserving the anchor center if currently visible.
    public func updateSize(_ diameter: Double) {
        let metrics = ReticleMetrics.forDiameter(diameter)
        guard reticleView.metrics != metrics else { return }

        reticleView.metrics = metrics
        let newSize = NSSize(width: metrics.panelSize, height: metrics.panelSize)
        if panel.isVisible {
            let oldFrame = panel.frame
            let newOrigin = CGPoint(
                x: round(oldFrame.midX - newSize.width / 2.0),
                y: round(oldFrame.midY - newSize.height / 2.0)
            )
            panel.setFrame(NSRect(origin: newOrigin, size: newSize), display: true)
        } else {
            panel.setContentSize(newSize)
        }
        reticleView.frame = NSRect(origin: .zero, size: newSize)
        reticleView.needsDisplay = true
    }

    /// Translates Quartz pointer coordinates to Cocoa screen coordinates and displays the reticle centered there.
    public func show(atQuartzPoint point: CGPoint, verticalOnly: Bool) {
        let primaryHeight = primaryScreenHeight()
        let cocoaPoint = ScrollMath.quartzToCocoa(point: point, primaryScreenHeight: primaryHeight)
        let size = panel.frame.size
        let origin = CGPoint(
            x: round(cocoaPoint.x - size.width / 2.0),
            y: round(cocoaPoint.y - size.height / 2.0)
        )
        panel.setFrameOrigin(origin)
        reticleView.verticalOnly = verticalOnly
        reticleView.direction = .idle
        reticleView.needsDisplay = true
        panel.orderFrontRegardless()
    }

    /// Redraws directional chevron highlights when pointer movement crosses an axis threshold.
    public func updateDirection(_ direction: ReticleDirection, verticalOnly: Bool) {
        guard panel.isVisible else { return }
        if reticleView.direction != direction || reticleView.verticalOnly != verticalOnly {
            reticleView.direction = direction
            reticleView.verticalOnly = verticalOnly
            reticleView.needsDisplay = true
        }
    }

    /// Hides the reticle window when auto-scroll returns to idle.
    public func hide() {
        if panel.isVisible {
            panel.orderOut(nil)
        }
    }

    /// Resolves the primary display height used as the reference origin for Quartz Y-flipping.
    private func primaryScreenHeight() -> CGFloat {
        if let primary = NSScreen.screens.first(where: { $0.frame.origin == .zero }) {
            return primary.frame.height
        }
        return NSScreen.main?.frame.height ?? CGDisplayBounds(CGMainDisplayID()).height
    }
}

/// Custom CoreGraphics `NSView` drawing the translucent reticle disc, rim, center dot, and directional arrows.
private final class ReticleView: NSView {
    var direction: ReticleDirection = .idle
    var verticalOnly: Bool = false
    var metrics: ReticleMetrics = .forDiameter(30.0)

    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let radius = metrics.radius
        let scale = metrics.scale
        let circleRect = CGRect(
            x: center.x - radius,
            y: center.y - radius,
            width: radius * 2.0,
            height: radius * 2.0
        )

        // Outer soft drop shadow + dark translucent disc
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -1.5 * scale),
            blur: 4.0 * scale,
            color: NSColor.black.withAlphaComponent(0.38).cgColor
        )
        ctx.setFillColor(NSColor(calibratedWhite: 0.10, alpha: 0.86).cgColor)
        ctx.fillEllipse(in: circleRect)
        ctx.restoreGState()

        // Crisp subtle rim
        let strokeWidth = max(1.0, 1.0 * scale)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.42).cgColor)
        ctx.setLineWidth(strokeWidth)
        ctx.strokeEllipse(in: circleRect.insetBy(dx: strokeWidth / 2.0, dy: strokeWidth / 2.0))

        // Center anchor dot
        let dotRadius: CGFloat = 2.3 * scale
        let dotRect = CGRect(
            x: center.x - dotRadius,
            y: center.y - dotRadius,
            width: dotRadius * 2.0,
            height: dotRadius * 2.0
        )
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.95).cgColor)
        ctx.fillEllipse(in: dotRect)

        // Directional arrows (Cocoa coordinates: +y is up)
        let upActive = (direction == .up || direction == .upLeft || direction == .upRight)
        let downActive = (direction == .down || direction == .downLeft || direction == .downRight)
        let leftActive = (direction == .left || direction == .upLeft || direction == .downLeft)
        let rightActive = (direction == .right || direction == .upRight || direction == .downRight)

        drawArrow(ctx: ctx, center: center, angle: .pi / 2, scale: scale, active: upActive)
        drawArrow(ctx: ctx, center: center, angle: -.pi / 2, scale: scale, active: downActive)
        if !verticalOnly {
            drawArrow(ctx: ctx, center: center, angle: .pi, scale: scale, active: leftActive)
            drawArrow(ctx: ctx, center: center, angle: 0, scale: scale, active: rightActive)
        }
    }

    /// Draws one directional triangle rotated around `center`, glowing cyan when `active`.
    private func drawArrow(ctx: CGContext, center: CGPoint, angle: CGFloat, scale: CGFloat, active: Bool) {
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: angle)

        let tipX: CGFloat = 11.4 * scale
        let baseX: CGFloat = 7.4 * scale
        let halfWidth: CGFloat = 3.1 * scale

        let path = CGMutablePath()
        path.move(to: CGPoint(x: tipX, y: 0))
        path.addLine(to: CGPoint(x: baseX, y: halfWidth))
        path.addLine(to: CGPoint(x: baseX, y: -halfWidth))
        path.closeSubpath()

        let color = active
            ? NSColor.systemCyan.withAlphaComponent(1.0)
            : NSColor.white.withAlphaComponent(0.42)
        ctx.setFillColor(color.cgColor)
        ctx.addPath(path)
        ctx.fillPath()
        ctx.restoreGState()
    }
}
