import AppKit
import CoreGraphics
import Foundation

@MainActor
public final class ReticleWindowController {
    private let panel: NSPanel
    private let reticleView: ReticleView

    public init() {
        let size: CGFloat = 40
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
        panel.contentView = view

        self.panel = panel
        self.reticleView = view
    }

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

    public func updateDirection(_ direction: ReticleDirection, verticalOnly: Bool) {
        guard panel.isVisible else { return }
        if reticleView.direction != direction || reticleView.verticalOnly != verticalOnly {
            reticleView.direction = direction
            reticleView.verticalOnly = verticalOnly
            reticleView.needsDisplay = true
        }
    }

    public func hide() {
        if panel.isVisible {
            panel.orderOut(nil)
        }
    }

    private func primaryScreenHeight() -> CGFloat {
        if let primary = NSScreen.screens.first(where: { $0.frame.origin == .zero }) {
            return primary.frame.height
        }
        return NSScreen.main?.frame.height ?? CGDisplayBounds(CGMainDisplayID()).height
    }
}

private final class ReticleView: NSView {
    var direction: ReticleDirection = .idle
    var verticalOnly: Bool = false

    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let radius: CGFloat = 15.0
        let circleRect = CGRect(
            x: center.x - radius,
            y: center.y - radius,
            width: radius * 2.0,
            height: radius * 2.0
        )

        // Outer soft drop shadow + dark translucent disc
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -1.5),
            blur: 4.0,
            color: NSColor.black.withAlphaComponent(0.38).cgColor
        )
        ctx.setFillColor(NSColor(calibratedWhite: 0.10, alpha: 0.86).cgColor)
        ctx.fillEllipse(in: circleRect)
        ctx.restoreGState()

        // Crisp subtle rim
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.42).cgColor)
        ctx.setLineWidth(1.0)
        ctx.strokeEllipse(in: circleRect.insetBy(dx: 0.5, dy: 0.5))

        // Center anchor dot
        let dotRadius: CGFloat = 2.3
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

        drawArrow(ctx: ctx, center: center, angle: .pi / 2, active: upActive)
        drawArrow(ctx: ctx, center: center, angle: -.pi / 2, active: downActive)
        if !verticalOnly {
            drawArrow(ctx: ctx, center: center, angle: .pi, active: leftActive)
            drawArrow(ctx: ctx, center: center, angle: 0, active: rightActive)
        }
    }

    private func drawArrow(ctx: CGContext, center: CGPoint, angle: CGFloat, active: Bool) {
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: angle)

        let tipX: CGFloat = 11.4
        let baseX: CGFloat = 7.4
        let halfWidth: CGFloat = 3.1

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
