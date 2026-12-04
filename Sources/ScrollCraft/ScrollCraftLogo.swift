// File: ScrollCraftLogo.swift (Module: ScrollCraft)
// Renders the ScrollCraft menu bar monochrome disc glyph and the full-color popover header badge
// derived from Resources/AppIcon.icns.

import AppKit

/// Icon factory caching rendered `NSImage` assets for the menu bar item and popover header.
@MainActor
enum ScrollCraftLogo {
    /// Cache key differentiating size, rendering style (menu bar glyph vs full-color badge), and status.
    private struct CacheKey: Hashable {
        let size: Int
        let isMenuBar: Bool
        let isEnabled: Bool
        let hasIssue: Bool
    }

    /// In-memory icon cache keyed by visual state to avoid re-drawing on every SwiftUI update.
    private static var cache: [CacheKey: NSImage] = [:]

    /// Lazily loads `AppIcon.icns` and crops away its white outer padding and shadow margin.
    private static let squircleCGImage: CGImage? = {
        let sourceImage: NSImage? =
            Bundle.main.url(forResource: "AppIcon", withExtension: "icns")
                .flatMap(NSImage.init(contentsOf:))
            ?? NSApp?.applicationIconImage

        guard let sourceImage else { return nil }

        // Pick the highest-resolution representation so we crop cleanly without blurry upscaling.
        var fullCG: CGImage?
        if let bestRep = sourceImage.representations.max(by: { $0.pixelsWide < $1.pixelsWide }) {
            var rect = NSRect(origin: .zero, size: NSSize(width: bestRep.pixelsWide, height: bestRep.pixelsHigh))
            fullCG = sourceImage.cgImage(forProposedRect: &rect, context: nil, hints: nil)
        }
        if fullCG == nil {
            fullCG = sourceImage.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
        guard let fullCG else { return nil }

        // AppIcon.icns contains a centered 824x824 squircle inside a 1024x1024 canvas with white margins.
        // Crop symmetrically around the rounded tile edges to exclude white background corners.
        let width = CGFloat(fullCG.width)
        let height = CGFloat(fullCG.height)
        let insetX = floor(width * (104.0 / 1024.0))
        let insetY = floor(height * (104.0 / 1024.0))
        let cropRect = CGRect(
            x: insetX,
            y: insetY,
            width: max(1, width - insetX * 2),
            height: max(1, height - insetY * 2)
        )
        return fullCG.cropping(to: cropRect)
    }()

    /// Draws a 18x18 template disc matching the inner circular dial of the ScrollCraft app icon.
    static func menuBarImage(isEnabled: Bool, hasIssue: Bool) -> NSImage {
        let size: CGFloat = 18
        let key = CacheKey(size: Int(size), isMenuBar: true, isEnabled: isEnabled, hasIssue: hasIssue)
        if let cached = cache[key] {
            return cached
        }

        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { bounds in
            let center = NSPoint(x: bounds.midX, y: bounds.midY)
            let radius: CGFloat = 8.25
            // Dim slightly only when ScrollCraft is paused so active state remains solid white.
            let alpha: CGFloat = isEnabled ? 1.0 : 0.45

            // 1. Solid filled disc matching the inner app-logo dial
            NSColor.black.withAlphaComponent(alpha).setFill()
            let discRect = NSRect(
                x: center.x - radius,
                y: center.y - radius,
                width: radius * 2,
                height: radius * 2
            )
            NSBezierPath(ovalIn: discRect).fill()

            // 2. Cut out 4 directional triangles & central scroll pill
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current?.compositingOperation = .destinationOut
            NSColor.black.setFill()

            // Proportional chevron anchor distances scaled to the 18pt disc radius.
            let apexDist = radius * 0.80
            let baseDist = radius * 0.49
            let triHalfSpan = radius * 0.27

            // Helper to fill and punch out a three-vertex chevron path.
            func cutTriangle(_ p1: NSPoint, _ p2: NSPoint, _ p3: NSPoint) {
                let tri = NSBezierPath()
                tri.move(to: p1)
                tri.line(to: p2)
                tri.line(to: p3)
                tri.close()
                tri.fill()
            }

            // Top & bottom triangles
            cutTriangle(
                NSPoint(x: center.x, y: center.y + apexDist),
                NSPoint(x: center.x - triHalfSpan, y: center.y + baseDist),
                NSPoint(x: center.x + triHalfSpan, y: center.y + baseDist)
            )
            cutTriangle(
                NSPoint(x: center.x, y: center.y - apexDist),
                NSPoint(x: center.x - triHalfSpan, y: center.y - baseDist),
                NSPoint(x: center.x + triHalfSpan, y: center.y - baseDist)
            )

            // Left & right triangles
            cutTriangle(
                NSPoint(x: center.x - apexDist, y: center.y),
                NSPoint(x: center.x - baseDist, y: center.y + triHalfSpan),
                NSPoint(x: center.x - baseDist, y: center.y - triHalfSpan)
            )
            cutTriangle(
                NSPoint(x: center.x + apexDist, y: center.y),
                NSPoint(x: center.x + baseDist, y: center.y + triHalfSpan),
                NSPoint(x: center.x + baseDist, y: center.y - triHalfSpan)
            )

            // Center vertical scroll-wheel pill cutout
            let pillWidth: CGFloat = 3.2
            let pillHeight: CGFloat = 6.0
            let pillRect = NSRect(
                x: center.x - pillWidth / 2,
                y: center.y - pillHeight / 2,
                width: pillWidth,
                height: pillHeight
            )
            NSBezierPath(roundedRect: pillRect, xRadius: pillWidth / 2, yRadius: pillWidth / 2).fill()

            NSGraphicsContext.restoreGraphicsState()

            // 3. Solid center anchor dot inside the pill cutout
            NSColor.black.withAlphaComponent(alpha).setFill()
            let dotRadius: CGFloat = 0.9
            let dotRect = NSRect(
                x: center.x - dotRadius,
                y: center.y - dotRadius,
                width: dotRadius * 2,
                height: dotRadius * 2
            )
            NSBezierPath(ovalIn: dotRect).fill()

            return true
        }

        // Mark as a template so AppKit tints it solid white on dark menu bars and black on light bars.
        image.isTemplate = true
        cache[key] = image
        return image
    }

    /// Returns the full-color rounded app icon badge for the popover header.
    static func headerImage(size: CGFloat = 28, isEnabled: Bool, hasIssue: Bool) -> NSImage {
        badgeImage(size: size, isEnabled: isEnabled, hasIssue: hasIssue)
    }

    /// Renders and caches the full-color squircle badge with optional warning dot overlay.
    private static func badgeImage(size: CGFloat, isEnabled: Bool, hasIssue: Bool) -> NSImage {
        let key = CacheKey(size: Int(size.rounded()), isMenuBar: false, isEnabled: isEnabled, hasIssue: hasIssue)
        if let cached = cache[key] {
            return cached
        }

        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { bounds in
            // Clip drawing to the squircle geometry matching AppIcon.svg proportions.
            let inset: CGFloat = size <= 20 ? 0.5 : 0.0
            let drawRect = bounds.insetBy(dx: inset, dy: inset)
            let cornerRadius = drawRect.width * (185.0 / 824.0)
            let clipPath = NSBezierPath(roundedRect: drawRect, xRadius: cornerRadius, yRadius: cornerRadius)

            NSGraphicsContext.saveGraphicsState()
            clipPath.addClip()
            NSGraphicsContext.current?.imageInterpolation = .high

            // Draw the cropped artwork or an accent-colored fallback rectangle if missing.
            if let cgImage = squircleCGImage {
                let croppedImage = NSImage(cgImage: cgImage, size: drawRect.size)
                croppedImage.draw(
                    in: drawRect,
                    from: NSRect(origin: .zero, size: drawRect.size),
                    operation: .sourceOver,
                    fraction: isEnabled ? 1.0 : 0.45
                )
            } else {
                NSColor.controlAccentColor.withAlphaComponent(isEnabled ? 1.0 : 0.45).setFill()
                clipPath.fill()
            }
            NSGraphicsContext.restoreGraphicsState()

            // Add a faint outer stroke so the dark obsidian tile stays separated from dark surfaces.
            let rimPath = NSBezierPath(
                roundedRect: drawRect.insetBy(dx: 0.25, dy: 0.25),
                xRadius: cornerRadius,
                yRadius: cornerRadius
            )
            rimPath.lineWidth = 0.5
            NSColor.white.withAlphaComponent(isEnabled ? 0.22 : 0.12).setStroke()
            rimPath.stroke()

            // Overlay an orange warning dot in the upper-right corner if permissions or event tap failed.
            if hasIssue {
                let dotSize = max(5.0, round(size * 0.28))
                let dotRect = NSRect(
                    x: bounds.maxX - dotSize - 0.5,
                    y: bounds.maxY - dotSize - 0.5,
                    width: dotSize,
                    height: dotSize
                )
                let haloPath = NSBezierPath(ovalIn: dotRect.insetBy(dx: -1.0, dy: -1.0))
                NSColor.black.withAlphaComponent(0.75).setFill()
                haloPath.fill()

                let dotPath = NSBezierPath(ovalIn: dotRect)
                NSColor.systemOrange.setFill()
                dotPath.fill()
            }

            return true
        }

        // Render full color without template tinting.
        image.isTemplate = false
        cache[key] = image
        return image
    }
}
