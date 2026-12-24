import AppKit

@MainActor
private enum Ink {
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

/// Keep the interactive capture path independent of SwiftUI's first-window initialization.
@MainActor
final class CaptureToolbar: NSView {
    init(finish: @escaping (CaptureAction) -> Void) {
        super.init(frame: CGRect(x: 0, y: 0, width: 442, height: 44))
        wantsLayer = true
        layer?.cornerRadius = 13
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = Ink.background.cgColor
        layer?.borderColor = Ink.edge.cgColor
        layer?.borderWidth = 0.7
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
        shadow.shadowOffset = CGSize(width: 0, height: -3)
        shadow.shadowBlurRadius = 9
        self.shadow = shadow
        let options: [(CaptureAction, String, String, String, CGFloat)] = [
            (.cancel, "取消", "xmark", "Esc", 56),
            (.edit, "编辑", "square.and.pencil", "⌘E", 92),
            (.save, "保存", "square.and.arrow.down", "⌘S", 92),
            (.pin, "贴图", "pin", "⌘T", 92),
            (.copy, "复制", "doc.on.doc", "↩", 82),
        ]
        var x: CGFloat = 6
        for (action, title, symbol, key, width) in options {
            let button = CaptureButton(frame: CGRect(x: x, y: 6, width: width, height: 32),
                                       title: title, symbol: symbol, key: key, action: action, finish: finish)
            addSubview(button)
            x += width + 4
        }
    }

    required init?(coder: NSCoder) { nil }
}

@MainActor
private final class CaptureButton: NSButton {
    private let command: CaptureAction
    private let shortcut: String
    private let finish: (CaptureAction) -> Void
    private var hovered = false

    init(frame: CGRect, title: String, symbol: String, key: String, action: CaptureAction,
         finish: @escaping (CaptureAction) -> Void) {
        command = action
        shortcut = key
        self.finish = finish
        super.init(frame: frame)
        self.title = title
        image = Ink.symbol(symbol, size: 13, color: .white)
        isBordered = false
        self.action = #selector(clicked)
        target = self
        setAccessibilityLabel(title)
        toolTip = "\(title)  \(key)"
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .inVisibleRect, .activeAlways],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { nil }
    @objc private func clicked() { finish(command) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        let primary = command == .copy
        let color = primary ? NSColor(srgbRed: 0.08, green: 0.45, blue: 0.98, alpha: 1) : .clear
        let tile = NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8)
        color.setFill()
        tile.fill()
        if isHighlighted || hovered {
            NSColor.white.withAlphaComponent(isHighlighted ? 0.23 : 0.11).setFill()
            tile.fill()
        }
        let label: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.white,
        ]
        let hint: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(primary ? 0.94 : 0.72),
        ]
        let name = command == .cancel ? "" : title
        let size = name.size(withAttributes: label)
        let key = shortcut.size(withAttributes: hint)
        let left = round((bounds.width - 22 - size.width - key.width) / 2)
        if let image {
            let frame = CGRect(origin: CGPoint(x: left + 7 - image.size.width / 2, y: bounds.midY - image.size.height / 2),
                               size: image.size)
            image.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        name.draw(at: CGPoint(x: left + 19, y: (bounds.height - size.height) / 2), withAttributes: label)
        shortcut.draw(at: CGPoint(x: left + 24 + size.width, y: (bounds.height - key.height) / 2), withAttributes: hint)
    }
}
