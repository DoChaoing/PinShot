import AppKit
import Carbon.HIToolbox

@MainActor
package final class CaptureView: NSView {
    private let shot: Shot
    private var image: CGImage { shot.image }
    private let geometry: CaptureGeometry
    private var selection: Selection
    private var onAction: ((CaptureAction, ImageEdits?) -> Void)?
    private let shades = (0..<4).map { _ in CALayer() }
    private let border = CALayer()
    private let dots = Selection.Handle.allCases.map { _ in CALayer() }
    private let badge = Badge()
    private var editor: EditorCanvas?
    private var tool: EditTool?
    private var controlsHidden = false
    private var controlsAttached = false
    private lazy var toolbar = CaptureToolbar(maxWidth: bounds.width - 16) { [weak self] in self?.perform($0) }
    private lazy var palette = CaptureToolbar(maxWidth: bounds.width - 16, palette: true) { [weak self] in self?.perform($0) }

    package override var isFlipped: Bool { true }
    package override var acceptsFirstResponder: Bool { true }
    package override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    package override var wantsUpdateLayer: Bool { true }
    package override func updateLayer() { layer?.contents = image }

    init(shot: Shot, screenFrame: CGRect, onAction: @escaping (CaptureAction, ImageEdits?) -> Void) {
        self.shot = shot
        geometry = CaptureGeometry(screen: screenFrame, pixels: CGSize(width: shot.image.width, height: shot.image.height))
        selection = Selection(size: screenFrame.size)
        self.onAction = onAction
        super.init(frame: CGRect(origin: .zero, size: screenFrame.size))
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.contents = image
        let accent = NSColor(srgbRed: 0.24, green: 0.86, blue: 1, alpha: 1).cgColor
        for shade in shades {
            shade.backgroundColor = CGColor(red: 0.01, green: 0.03, blue: 0.09, alpha: 0.47)
            layer?.addSublayer(shade)
        }
        border.borderWidth = 1.5
        border.borderColor = accent
        layer?.addSublayer(border)
        for dot in dots {
            dot.backgroundColor = CGColor(gray: 1, alpha: 1)
            dot.borderColor = accent
            dot.cornerRadius = 4
            dot.borderWidth = 1.5
            layer?.addSublayer(dot)
        }
        addSubview(badge)
        refresh()
    }

    required init?(coder: NSCoder) { nil }

    private func prepareEditor(in rect: CGRect) {
        guard editor == nil else { return }
        let canvas = EditorCanvas(shot, selection: rect)
        canvas.onChange = { [weak self] in
            guard let self, let area = self.editor?.edits.visible else { return }
            self.selection.replace(area)
            self.refresh()
        }
        editor = canvas
        addSubview(canvas, positioned: .below, relativeTo: toolbar)
    }

    private func perform(_ command: CaptureControl) {
        guard let rect = selection.rect, !selection.isDragging, onAction != nil else { return }
        if case .finish(let action) = command { finish(action); return }
        editor?.finishText()
        window?.makeFirstResponder(self)
        switch command {
        case .move: tool = nil
        case .tool(let value):
            prepareEditor(in: rect)
            tool = value
            editor?.select(value)
        case .ink(let ink): editor?.color = ink
        case .width(let width): editor?.thickness = width
        case .undo, .redo: editor?.step(redo: command == .redo)
        case .finish, .dragPin, .apply: break
        }
        refresh()
    }

    func escape() {
        if editor?.cancelCurrentInput() == true { return }
        if selection.cancelDrag() { refresh(); return }
        finish(.cancel)
    }

    func finish(_ action: CaptureAction) {
        guard let callback = onAction else { return }
        guard action == .cancel || (selection.rect != nil && !selection.isDragging && editor?.isDrawing != true)
        else { return }
        onAction = nil
        editor?.finishText(discard: action == .cancel)
        guard action != .cancel, let rect = selection.rect else { callback(.cancel, nil); return }
        callback(action, editor?.edits ?? ImageEdits(shot, selection: rect))
    }

    private func commitSelection() {
        if let rect = selection.rect, let area = geometry.aligned(rect) {
            selection.replace(area)
            editor?.reframe(area)
        } else if let previous = editor?.edits.visible {
            selection.replace(previous)
        }
        refresh()
    }

    private func refresh() {
        // The screen image stays in one layer. Only four rectangular shades, a hairline,
        // and a small measurement badge change during a drag.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let rect = selection.rect ?? .zero
        shades[0].frame = CGRect(x: 0, y: 0, width: bounds.width, height: rect.minY)
        shades[1].frame = CGRect(x: 0, y: rect.maxY, width: bounds.width, height: bounds.height - rect.maxY)
        shades[2].frame = CGRect(x: 0, y: rect.minY, width: rect.minX, height: rect.height)
        shades[3].frame = CGRect(x: rect.maxX, y: rect.minY, width: bounds.width - rect.maxX, height: rect.height)
        let completed = !selection.isDragging && !rect.isEmpty
        border.isHidden = rect.isEmpty
        border.frame = rect.insetBy(dx: -1.5, dy: -1.5)
        let handles = selection.hasHandles && !controlsHidden
        for (dot, handle) in zip(dots, Selection.Handle.allCases) {
            dot.isHidden = !handles
            if handles {
                let point = handle.point(in: rect)
                dot.frame = CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8)
            }
        }
        if let pixels = geometry.pixelRect(rect) {
            badge.set("\(Int(pixels.width)) × \(Int(pixels.height)) px", symbol: "rectangle.dashed")
            let y = rect.minY >= 46 ? rect.minY - 40 : rect.minY + 10
            positionBadge(x: rect.minX, y: y)
        } else {
            badge.set("拖动框选   ·   ⌘A 全屏   ·   Esc 取消", symbol: "viewfinder")
            positionBadge(x: bounds.midX - badge.frame.width / 2, y: 52)
        }
        let show = completed && !controlsHidden
        if show && !controlsAttached {
            addSubview(toolbar)
            addSubview(palette)
            controlsAttached = true
        }
        if controlsAttached {
            toolbar.isHidden = !show
            palette.isHidden = !show || tool?.usesInk != true
        }
        if let editor, editor.isHidden != selection.isDragging { editor.isHidden = selection.isDragging }
        badge.isHidden = controlsHidden || (show && tool != nil && badge.frame.intersects(rect))
        if show {
            toolbar.update(tool: tool, editor: editor)
            if !palette.isHidden { palette.update(tool: tool, editor: editor) }
            positionToolbar(below: rect)
        }
        if !selection.isDragging { window?.invalidateCursorRects(for: self) }
    }

    private func positionBadge(x: CGFloat, y: CGFloat) {
        let rect = CGRect(x: x.rounded(), y: y.rounded(), width: badge.frame.width, height: badge.frame.height)
        let origin = rect.contained(in: bounds.insetBy(dx: 8, dy: 8)).origin
        if badge.frame.origin != origin { badge.setFrameOrigin(origin) }
    }

    private func positionToolbar(below rect: CGRect) {
        let size = toolbar.frame.size
        let safe = bounds.insetBy(dx: 8, dy: 8)
        // Leave room for the palette before it opens so switching tools doesn't move the bar.
        let height = size.height + 6 + palette.frame.height
        let below = safe.maxY - rect.maxY - 12
        let above = rect.minY - safe.minY - 12
        let down = below >= height || (above < height && below >= size.height)
        let y = down ? rect.maxY + 12 : above >= size.height ? rect.minY - size.height - 12 : rect.maxY - size.height - 14
        let position = CGPoint(x: (rect.maxX - size.width).rounded(), y: y.rounded())
        toolbar.frame = CGRect(origin: position, size: size).contained(in: safe)
        if !palette.isHidden {
            let under = toolbar.frame.maxY + 6
            let over = toolbar.frame.minY - palette.frame.height - 6
            let paletteY = (down && under + palette.frame.height <= safe.maxY) || over < safe.minY ? under : over
            palette.frame = CGRect(origin: CGPoint(x: toolbar.frame.minX, y: paletteY), size: palette.frame.size)
                .contained(in: safe)
        }
        if toolbar.frame.insetBy(dx: -5, dy: -5).intersects(badge.frame) ||
            (!palette.isHidden && palette.frame.insetBy(dx: -5, dy: -5).intersects(badge.frame)) {
            let top = palette.isHidden ? toolbar.frame.minY : min(toolbar.frame.minY, palette.frame.minY)
            if top >= 46 { positionBadge(x: rect.minX, y: top - 38) }
            else { badge.isHidden = true }
        }
    }

    package override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
        if let rect = selection.rect {
            addCursorRect(rect, cursor: tool == nil ? .openHand : tool == .text ? .iBeam : .crosshair)
            for handle in Selection.Handle.allCases where !controlsHidden && selection.hasHandles {
                let hit = handle.hitRect(in: rect, alongEdges: tool == nil)
                addCursorRect(hit, cursor: handle.cursor)
            }
        }
        if controlsAttached, !toolbar.isHidden { addCursorRect(toolbar.frame, cursor: .arrow) }
        if controlsAttached, !palette.isHidden { addCursorRect(palette.frame, cursor: .arrow) }
    }

    package override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        editor?.finishText()
        let handle = controlsHidden ? nil : selection.handle(at: point, alongEdges: tool == nil)
        if tool != nil, let editor, handle == nil {
            if selection.rect?.contains(point) == true { editor.mouseDown(with: event) }
            return
        }
        if event.clickCount == 2, tool == nil, selection.rect?.contains(point) == true {
            finish(.copy)
            return
        }
        selection.begin(point, handle: handle)
        refresh()
    }

    package override func mouseDragged(with event: NSEvent) {
        if editor?.isDrawing == true { editor?.mouseDragged(with: event); return }
        guard selection.isDragging else { return }
        let previous = selection.rect
        selection.update(convert(event.locationInWindow, from: nil))
        if previous != selection.rect { refresh() }
    }

    package override func mouseUp(with event: NSEvent) {
        if editor?.isDrawing == true { editor?.mouseUp(with: event); return }
        guard selection.isDragging else { return }
        selection.end(convert(event.locationInWindow, from: nil))
        commitSelection()
    }

    package override func rightMouseDown(with event: NSEvent) { finish(.cancel) }

    package override func keyDown(with event: NSEvent) {
        if !handle(event) { super.keyDown(with: event) }
    }

    func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let code = Int(event.keyCode)
        if editor?.isTyping == true, !flags.contains(.command) { return false }
        let key = event.charactersIgnoringModifiers?.lowercased()
        if flags == .command, key == "a" {
            guard editor?.isTyping != true, !selection.isDragging, editor?.isDrawing != true else { return false }
            if let rect = selection.rect {
                guard rect != bounds else { return true }
                prepareEditor(in: rect)
                editor?.reframe(bounds)
            } else {
                selection.replace(bounds)
                refresh()
            }
            return true
        }
        if flags == .command || flags == [.shift, .command], key == "z" {
            perform(flags.contains(.shift) ? .redo : .undo)
            return true
        }
        if flags.isEmpty, selection.rect != nil, !selection.isDragging, editor?.isDrawing != true {
            if code == kVK_Space { finish(.pin); return true }
            if key == "v" { perform(.move); return true }
            if let value = EditTool.matching(key) {
                perform(.tool(value))
                return true
            }
            if code == kVK_Tab { controlsHidden.toggle(); refresh(); return true }
        }
        switch code {
        case kVK_Escape: if !event.isARepeat { escape() }
        case kVK_Return, kVK_ANSI_KeypadEnter: finish(.copy)
        case kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow:
            guard !selection.isDragging, editor?.isDrawing != true, flags.isEmpty || flags == .shift else { return false }
            let step: CGFloat = flags == .shift ? 10 : 1
            let dx: CGFloat = code == kVK_LeftArrow ? -step : code == kVK_RightArrow ? step : 0
            let dy: CGFloat = code == kVK_UpArrow ? -step : code == kVK_DownArrow ? step : 0
            selection.nudge(dx: dx * bounds.width / CGFloat(image.width),
                            dy: dy * bounds.height / CGFloat(image.height))
            commitSelection()
        default:
            guard flags == .command else { return false }
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "t", "v": finish(.pin)
            case "e": finish(.edit)
            case "c": finish(.copy)
            case "s": finish(.save)
            default: return false
            }
        }
        return true
    }
}

private extension Selection.Handle {
    @MainActor var cursor: NSCursor {
        if axes.x == 0 { return .resizeUpDown }
        if axes.y == 0 { return .resizeLeftRight }
        if #available(macOS 15, *) {
            return .frameResize(position: axes.x == axes.y ? .topLeft : .topRight, directions: .all)
        }
        return .crosshair
    }
}
