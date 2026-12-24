import AppKit

@MainActor
enum Ink {
    static let background = NSColor(srgbRed: 0.075, green: 0.10, blue: 0.16, alpha: 0.96)
    static let edge = NSColor.white.withAlphaComponent(0.19)
    static let cyan = NSColor(srgbRed: 0.23, green: 0.84, blue: 0.98, alpha: 1)

    static func symbol(_ name: String, size: CGFloat, color: NSColor) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: size, weight: .medium)
            .applying(.init(paletteColors: [color]))
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config)
    }
}

/// The badge has its own small backing store, so changing a percentage or a dimension
/// never invalidates the image below it.
@MainActor
final class Badge: NSView {
    private var text = ""
    private var symbol = ""
    private var icon: NSImage?
    private let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.white,
    ]

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Ink.background.cgColor
        layer?.borderColor = Ink.edge.cgColor
        layer?.borderWidth = 0.7
        layer?.cornerRadius = 9
        layer?.cornerCurve = .continuous
    }

    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func set(_ value: String, symbol: String) {
        guard value != text || self.symbol != symbol else { return }
        if self.symbol != symbol {
            self.symbol = symbol
            icon = Ink.symbol(symbol, size: 12, color: Ink.cyan)
        }
        text = value
        let size = CGSize(width: ceil(text.size(withAttributes: attributes).width) + 44, height: 30)
        if size != frame.size { setFrameSize(size) }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if let icon {
            icon.draw(at: CGPoint(x: 18 - icon.size.width / 2, y: bounds.midY - icon.size.height / 2),
                      from: .zero, operation: .sourceOver, fraction: 1)
        }
        let height = text.size(withAttributes: attributes).height
        text.draw(at: CGPoint(x: 31, y: (bounds.height - height) / 2), withAttributes: attributes)
    }
}

@MainActor
enum Feedback {
    private static var current: NSPanel?
    private static var dismissal: Task<Void, Never>?
    static var capturing = false {
        didSet {
            if capturing { hide() }
        }
    }

    private static func hide() {
        dismissal?.cancel()
        dismissal = nil
        current?.close()
        current = nil
    }

    static func show(_ text: String, symbol: String = "checkmark.circle.fill") {
        guard !capturing, let screen = NSScreen.atPointer else { return }
        hide()
        let badge = Badge()
        badge.set(text, symbol: symbol)
        let frame = CGRect(x: screen.visibleFrame.midX - badge.frame.width / 2,
                           y: screen.visibleFrame.minY + 56, width: badge.frame.width, height: badge.frame.height)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.animationBehavior = .none
        panel.contentView = badge
        panel.orderFrontRegardless()
        current = panel
        dismissal = Task {
            do {
                try await Task.sleep(for: .milliseconds(1050))
                if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                    await NSAnimationContext.runAnimationGroup {
                        $0.duration = 0.14
                        panel.animator().alphaValue = 0
                    }
                }
                if current === panel { hide() }
            } catch { return }
        }
    }
}
