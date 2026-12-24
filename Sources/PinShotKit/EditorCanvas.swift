import AppKit
import Combine

@MainActor
package final class EditorCanvas: NSView, ObservableObject, NSTextFieldDelegate {
    @Published package private(set) var edits: ImageEdits
    @Published package private(set) var tool: EditTool = .arrow
    @Published var color: InkColor = .red
    @Published var thickness: CGFloat = 4
    @Published var exporting = false
    private let inline: Bool
    private let pin: Bool
    var movingPin = false
    var onChange: (() -> Void)?
    var isDrawing: Bool { !points.isEmpty }
    package var isTyping: Bool { input != nil }
    private let preview = CAShapeLayer()
    private var points: [CGPoint] = []
    private var input: NSTextField?
    private var textOrigin = CGPoint.zero
    package override var isFlipped: Bool { true }
    package override var acceptsFirstResponder: Bool { true }

    package init(_ shot: Shot, selection: CGRect? = nil, pin: Bool = false) {
        inline = selection != nil
        self.pin = pin
        edits = ImageEdits(shot, selection: selection)
        super.init(frame: selection ?? CGRect(x: 0, y: 0, width: 720, height: 400))
        wantsLayer = true
        preview.lineCap = .round
        preview.lineJoin = .round
        preview.masksToBounds = true
        layer?.addSublayer(preview)
    }

    required init?(coder: NSCoder) { nil }

    // The capture view arbitrates between handles, moving and drawing.
    package override func hitTest(_ point: NSPoint) -> NSView? { inline || movingPin ? nil : super.hitTest(point) }
    package override func acceptsFirstMouse(for event: NSEvent?) -> Bool { pin }

    package var imageFrame: CGRect {
        if inline || pin { return bounds }
        let rect = edits.visible
        let zoom = min(3, max(1, bounds.width - 48) / rect.width, max(1, bounds.height - 48) / rect.height)
        let w = rect.width * zoom, h = rect.height * zoom
        return CGRect(x: ((bounds.width - w) / 2).rounded(), y: ((bounds.height - h) / 2).rounded(), width: w, height: h)
    }

    package override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let frame = imageFrame
        if inline || pin {
            edits.draw(in: ctx, target: frame, includeSource: pin)
            return
        }
        NSGradient(starting: NSColor(srgbRed: 0.15, green: 0.18, blue: 0.24, alpha: 1),
                   ending: NSColor(srgbRed: 0.065, green: 0.085, blue: 0.135, alpha: 1))?.draw(in: bounds, angle: 90)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 5), blur: 18, color: CGColor(gray: 0, alpha: 0.45))
        ctx.setFillColor(gray: 0.94, alpha: 1)
        ctx.fill(frame)
        ctx.restoreGState()
        edits.draw(in: ctx, target: frame)
        ctx.setStrokeColor(gray: 1, alpha: 0.2)
        ctx.stroke(frame.insetBy(dx: -0.5, dy: -0.5), width: 1)
    }

    package override func resetCursorRects() {
        guard !inline, !movingPin else { return }
        addCursorRect(imageFrame, cursor: tool == .text ? .iBeam : .crosshair)
    }

    package func select(_ tool: EditTool) {
        finishText()
        cancelDrag()
        self.tool = tool
        window?.invalidateCursorRects(for: self)
    }

    private func refresh() {
        if inline, frame != edits.visible { frame = edits.visible }
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
        onChange?()
    }

    func reframe(_ rect: CGRect) {
        guard inline, rect != edits.visible else { return }
        edits.reframe(rect)
        refresh()
    }

    package func step(redo: Bool = false) {
        guard !exporting else { return }
        finishText()
        cancelDrag()
        if redo { edits.redo() } else { edits.undo() }
        refresh()
    }

    private func imagePoint(_ local: CGPoint) -> CGPoint {
        let frame = imageFrame
        let area = edits.visible
        let scale = area.width / frame.width
        let point = local.clamped(to: frame)
        return CGPoint(x: area.minX + (point.x - frame.minX) * scale,
                       y: area.minY + (point.y - frame.minY) * area.height / frame.height)
    }

    package override func mouseDown(with event: NSEvent) {
        guard !exporting else { return }
        finishText()
        window?.makeFirstResponder(inline ? superview : self)
        let local = convert(event.locationInWindow, from: nil)
        guard imageFrame.contains(local) else { return }
        if tool == .text {
            startText(at: local)
        } else {
            points = [imagePoint(local)]
            showDraft()
        }
    }

    package override func mouseDragged(with event: NSEvent) {
        guard let first = points.first else { return }
        let point = imagePoint(convert(event.locationInWindow, from: nil))
        guard point != points.last else { return }
        if tool == .pen { points.append(point) } else { points = [first, point] }
        showDraft()
    }

    package override func mouseUp(with event: NSEvent) {
        guard !points.isEmpty else { return }
        mouseDragged(with: event)
        edits.add(tool, points, color: color, width: thickness)
        cancelDrag()
        refresh()
    }

    private func showDraft() {
        let frame = imageFrame
        let area = edits.visible
        let zoom = frame.width / area.width
        let mark = ImageEdits.Mark(tool: tool, points: points, color: color, width: thickness, text: "")
        let region = tool == .crop || tool == .mosaic || tool == .cover
        var transform = CGAffineTransform(scaleX: zoom, y: zoom).translatedBy(x: -area.minX, y: -area.minY)
        // During a drag only the vector preview changes. Commit to the backing store on mouse-up.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        preview.frame = frame
        preview.lineWidth = region ? 1.5 : thickness * zoom
        preview.lineDashPattern = region ? [6, 4] : nil
        preview.strokeColor = region ? CGColor(gray: 1, alpha: 1) : color.cg
        preview.fillColor = tool == .cover ? CGColor(gray: 0, alpha: 1)
            : region ? CGColor(red: 0.12, green: 0.56, blue: 1, alpha: 0.25) : nil
        preview.path = mark.path.copy(using: &transform)
        CATransaction.commit()
    }

    private func cancelDrag() {
        points.removeAll(keepingCapacity: true)
        preview.path = nil
    }

    private func startText(at position: CGPoint) {
        let field = NSTextField()
        field.placeholderString = "输入文字，回车确认"
        field.font = .systemFont(ofSize: 15)
        field.isBezeled = true
        field.lineBreakMode = .byClipping
        field.usesSingleLineMode = true
        field.delegate = self
        let host = inline ? (superview ?? self) : self
        let width = min(340, max(30, host.bounds.width - 16), max(180, imageFrame.maxX - position.x))
        field.frame = CGRect(origin: convert(position, to: host), size: CGSize(width: width, height: 28))
            .contained(in: host.bounds.insetBy(dx: 8, dy: 8))
        textOrigin = imagePoint(position)
        input = field
        host.addSubview(field)
        window?.makeFirstResponder(field)
    }

    func finishText(discard: Bool = false) {
        guard let field = input else { return }
        input = nil
        let value = field.currentEditor()?.string ?? field.stringValue
        field.delegate = nil
        field.removeFromSuperview()
        if !discard {
            let area = edits.visible
            let font = NSFont.boldSystemFont(ofSize: thickness * 3 + 12)
            let size = value.size(withAttributes: [.font: font])
            let origin = CGRect(origin: textOrigin, size: size).contained(in: area).origin
            edits.add(.text, [origin], color: color, width: thickness, text: value)
            refresh()
        }
    }

    package func controlTextDidEndEditing(_ obj: Notification) { finishText() }

    package func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        if command == #selector(NSResponder.cancelOperation(_:)) {
            finishText(discard: true)
        } else if command == #selector(NSResponder.insertNewline(_:)) {
            finishText()
        } else {
            return false
        }
        window?.makeFirstResponder(inline ? superview : self)
        return true
    }

    func cancelCurrentInput() -> Bool {
        guard input != nil || !points.isEmpty else { return false }
        finishText(discard: true)
        cancelDrag()
        return true
    }
}

// Menu-bar applications have no Edit menu to dispatch field-editor shortcuts.
extension NSTextView {
    func handleEditingShortcut(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if flags == [.command, .shift], key == "z" { undoManager?.redo(); return true }
        guard flags == .command else { return false }
        switch key {
        case "a": selectAll(nil)
        case "c": copy(nil)
        case "x": cut(nil)
        case "v": pasteAsPlainText(nil)
        case "z": undoManager?.undo()
        default: return false
        }
        return true
    }
}
