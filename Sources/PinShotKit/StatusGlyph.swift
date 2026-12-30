import AppKit

/// A single-color, menu-size version of the app icon. Draw in points so AppKit
/// rasterizes it at the scale of the menu bar that is displaying it.
@MainActor
package enum StatusGlyph {
    package static func configure(_ button: NSStatusBarButton) {
        button.image = make()
        // A hover tooltip can linger over other windows or appear in a capture.
        // Keep the gesture instructions in Settings and the button readable by VoiceOver.
        button.setAccessibilityLabel("PinShot 截图与贴图")
    }

    private static func make() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.saveGState()
            defer { ctx.restoreGState() }
            ctx.translateBy(x: rect.midX, y: rect.midY)
            ctx.scaleBy(x: rect.width / 18, y: rect.height / 18)
            ctx.setStrokeColor(gray: 0, alpha: 1)
            ctx.setLineWidth(1.65)
            ctx.setLineCap(.round)
            for _ in 0..<4 {
                ctx.move(to: CGPoint(x: -7.6, y: 3.65))
                ctx.addArc(tangent1End: CGPoint(x: -7.6, y: 7.5),
                           tangent2End: CGPoint(x: -3.65, y: 7.5), radius: 2.55)
                ctx.addLine(to: CGPoint(x: -3.65, y: 7.5))
                ctx.strokePath()
                ctx.rotate(by: .pi / 2)
            }
            ctx.rotate(by: -.pi / 5)
            ctx.setFillColor(gray: 0, alpha: 1)
            ctx.addPath(CGPath(roundedRect: CGRect(x: -3.05, y: 3.1, width: 6.1, height: 1.75),
                               cornerWidth: 0.875, cornerHeight: 0.875, transform: nil))
            ctx.fillPath()
            ctx.move(to: CGPoint(x: -2.05, y: 3.6))
            ctx.addLine(to: CGPoint(x: -2.22, y: 1))
            ctx.addQuadCurve(to: CGPoint(x: -3.9, y: -1), control: CGPoint(x: -3.65, y: 0.4))
            ctx.addQuadCurve(to: CGPoint(x: -3.32, y: -1.6), control: CGPoint(x: -4, y: -1.6))
            ctx.addLine(to: CGPoint(x: -0.83, y: -1.6))
            ctx.addLine(to: CGPoint(x: -0.3, y: -5.3))
            ctx.addQuadCurve(to: CGPoint(x: 0.3, y: -5.3), control: CGPoint(x: 0, y: -6.3))
            ctx.addLine(to: CGPoint(x: 0.83, y: -1.6))
            ctx.addLine(to: CGPoint(x: 3.32, y: -1.6))
            ctx.addQuadCurve(to: CGPoint(x: 3.9, y: -1), control: CGPoint(x: 4, y: -1.6))
            ctx.addQuadCurve(to: CGPoint(x: 2.22, y: 1), control: CGPoint(x: 3.65, y: 0.4))
            ctx.addLine(to: CGPoint(x: 2.05, y: 3.6))
            ctx.closePath()
            ctx.fillPath()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "PinShot"
        return image
    }
}
