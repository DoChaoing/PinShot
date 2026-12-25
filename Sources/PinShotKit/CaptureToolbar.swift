import AppKit

enum CaptureControl: Equatable {
    case move, dragPin, apply, tool(EditTool), undo, redo, ink(InkColor), width(CGFloat), finish(CaptureAction)

    var label: (title: String, symbol: String, key: String) {
        switch self {
        case .move: ("调整选区", "cursorarrow", "V")
        case .dragPin: ("移动贴图", "hand.raised", "V")
        case .apply: ("完成", "checkmark", "↩")
        case .tool(let tool): (tool.rawValue, tool.icon, tool.shortcut)
        case .undo: ("撤销", "arrow.uturn.backward", "⌘Z")
        case .redo: ("重做", "arrow.uturn.forward", "⇧⌘Z")
        case .ink(let ink): ("\(ink.rawValue)色", "", "")
        case .width(let size): (size == 2 ? "细" : size == 4 ? "中" : "粗", "", "")
        case .finish(.edit): ("独立编辑窗口", "arrow.up.forward.app", "⌘E")
        case .finish(.save): ("保存", "square.and.arrow.down", "⌘S")
        case .finish(.pin): ("贴图", "pin", "空格 / ⌘V")
        case .finish(.cancel): ("取消", "xmark", "Esc")
        case .finish(.copy): ("复制", "doc.on.doc", "↩")
        }
    }
}

/// Native controls keep the selection path independent of SwiftUI window startup.
@MainActor
final class CaptureToolbar: NSView {
    private var buttons: [CaptureButton] = []
    private var dividers: [CGRect] = []

    init(maxWidth: CGFloat, palette: Bool = false, pin: Bool = false, perform: @escaping (CaptureControl) -> Void) {
        super.init(frame: .zero)
        wantsLayer = true
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        shadow.shadowOffset = CGSize(width: 0, height: -4)
        shadow.shadowBlurRadius = 12
        self.shadow = shadow

        let drawing: [CaptureControl] = [pin ? .dragPin : .move] + EditTool.allCases.map(CaptureControl.tool)
        let history: [CaptureControl] = [.undo, .redo]
        let outputs: [CaptureControl] = pin
            ? [.finish(.save), .finish(.copy), .finish(.cancel), .apply]
            : [.finish(.edit), .finish(.save), .finish(.pin), .finish(.cancel), .finish(.copy)]
        let primary: CaptureControl = pin ? .apply : .finish(.copy)
        let rows: [[[CaptureControl]]]
        if palette {
            rows = [[InkColor.allCases.map(CaptureControl.ink), [2, 4, 7].map(CaptureControl.width)]]
        } else if maxWidth < 538 {
            rows = [[drawing], [history, outputs]]
        } else if maxWidth >= 710 {
            rows = [[[drawing[0]], Array(drawing[1...4]), Array(drawing[5...]), history, outputs]]
        } else {
            rows = [[drawing, history, outputs]]
        }

        let wide = maxWidth >= 685 && !palette
        let side: CGFloat = palette ? 28 : 34
        let height = 12 + CGFloat(rows.count) * (side + 4) - 4
        var width: CGFloat = 0
        for (index, groups) in rows.enumerated() {
            let count = groups.reduce(0) { $0 + $1.count }
            let hasCopy = groups.last?.last == primary
            let extra: CGFloat = hasCopy ? (wide ? 98 : 36) : 0
            let space = maxWidth - 12 - CGFloat(groups.count - 1) * 12 - extra
            let step = min(side + 2, floor(space / CGFloat(count)))
            var x: CGFloat = 6
            let y = 6 + CGFloat(rows.count - index - 1) * (side + 4)
            for (group, controls) in groups.enumerated() {
                if group != 0 {
                    dividers.append(CGRect(x: x + 5, y: y + 7, width: 1, height: side - 14))
                    x += 12
                }
                for command in controls {
                    let copy = command == primary
                    let named = wide && (command == (pin ? .finish(.copy) : .finish(.pin)) || command == .finish(.save))
                    let w = step - 2 + (copy ? (wide ? 42 : 36) : named ? 28 : 0)
                    let button = CaptureButton(frame: CGRect(x: x, y: y, width: w, height: side),
                                               command: command, primary: copy, showTitle: copy || named, perform: perform)
                    if pin && command == .finish(.copy) { button.toolTip = "复制  ⌘C" }
                    addSubview(button)
                    buttons.append(button)
                    x += w + 2
                }
            }
            width = max(width, x + 4)
        }
        setFrameSize(CGSize(width: width, height: height))
    }

    required init?(coder: NSCoder) { nil }

    func update(tool: EditTool?, editor: EditorCanvas?) {
        for button in buttons {
            switch button.command {
            case .move, .dragPin: button.active = tool == nil
            case .tool(let value): button.active = value == tool
            case .ink(let value): button.active = value == editor?.color
            case .width(let value): button.active = value == editor?.thickness
            case .undo: button.isEnabled = editor?.edits.canUndo == true
            case .redo: button.isEnabled = editor?.edits.canRedo == true
            case .finish, .apply: break
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let panel = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 14, yRadius: 14)
        NSGradient(starting: NSColor(srgbRed: 0.065, green: 0.086, blue: 0.14, alpha: 0.99),
                   ending: NSColor(srgbRed: 0.14, green: 0.17, blue: 0.235, alpha: 0.99))?.draw(in: panel, angle: 90)
        Ink.edge.setStroke()
        panel.stroke()
        Ink.edge.setFill()
        for rect in dividers { rect.fill() }
    }

    // Do not start a new selection when the user clicks the space between tools.
    override func mouseDown(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}
}

@MainActor
private final class CaptureButton: NSButton {
    let command: CaptureControl
    private let showTitle: Bool
    private let primary: Bool
    private let perform: (CaptureControl) -> Void
    private var hovered = false
    var active = false {
        didSet {
            guard oldValue != active else { return }
            setAccessibilityValue(active)
            needsDisplay = true
        }
    }

    init(frame: CGRect, command: CaptureControl, primary: Bool, showTitle: Bool, perform: @escaping (CaptureControl) -> Void) {
        self.command = command
        self.primary = primary
        self.showTitle = showTitle
        self.perform = perform
        super.init(frame: frame)
        let info = command.label
        title = info.title
        if !info.symbol.isEmpty { image = Ink.symbol(info.symbol, size: showTitle ? 13 : 15, color: .white) }
        isBordered = false
        focusRingType = .none
        action = #selector(clicked)
        target = self
        setAccessibilityLabel(info.title)
        toolTip = info.key.isEmpty ? info.title : "\(info.title)  \(info.key)"
        if case .tool(let tool) = command, let hint = tool.shiftHint {
            toolTip = "\(info.title)  \(info.key) · \(hint)"
        }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .inVisibleRect, .activeAlways],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { nil }
    @objc private func clicked() { perform(command) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        let tile = NSBezierPath(roundedRect: bounds, xRadius: 9, yRadius: 9)
        if case .ink(let ink) = command {
            let box = CGRect(x: bounds.midX - 8, y: bounds.midY - 8, width: 16, height: 16)
            let circle = NSBezierPath(ovalIn: box)
            NSColor(cgColor: ink.cg)?.setFill()
            circle.fill()
            Ink.edge.setStroke()
            circle.stroke()
            if active || hovered {
                let ring = NSBezierPath(ovalIn: box.insetBy(dx: -3, dy: -3))
                ring.lineWidth = 1.5
                NSColor.white.withAlphaComponent(active ? 1 : 0.45).setStroke()
                ring.stroke()
            }
            return
        }
        if primary || active {
            let top = primary ? NSColor(srgbRed: 0.15, green: 0.58, blue: 1, alpha: 1) : Ink.cyan.withAlphaComponent(0.33)
            let bottom = primary ? NSColor(srgbRed: 0.08, green: 0.39, blue: 0.98, alpha: 1) : Ink.cyan.withAlphaComponent(0.14)
            NSGradient(starting: bottom, ending: top)?.draw(in: tile, angle: 90)
            (primary ? Ink.edge : Ink.cyan.withAlphaComponent(0.6)).setStroke()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 9, yRadius: 9).stroke()
        }
        if isEnabled && (isHighlighted || hovered) {
            NSColor.white.withAlphaComponent(isHighlighted ? 0.23 : 0.12).setFill()
            tile.fill()
        }
        if case .width(let value) = command {
            NSColor.white.setFill()
            let line = CGRect(x: bounds.midX - 8, y: bounds.midY - value / 2, width: 16, height: value)
            NSBezierPath(roundedRect: line, xRadius: value / 2, yRadius: value / 2).fill()
            return
        }
        guard let image else { return }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.white,
        ]
        let size = title.size(withAttributes: attrs)
        let x = (bounds.width - image.size.width - (showTitle ? size.width + 5 : 0)) / 2
        let box = CGRect(origin: CGPoint(x: x, y: bounds.midY - image.size.height / 2), size: image.size)
        image.draw(in: box, from: .zero, operation: .sourceOver, fraction: isEnabled ? 1 : 0.3,
                   respectFlipped: true, hints: nil)
        if showTitle { title.draw(at: CGPoint(x: box.maxX + 5, y: bounds.midY - size.height / 2), withAttributes: attrs) }
    }
}
