import AppKit
import Carbon.HIToolbox

/// A non-key child panel lets the toolbar extend beyond even a very small pin.
/// The image, keyboard focus and text field stay in the original window.
@MainActor
final class PinTools: NSPanel {
    private unowned let pin: PinPanel
    let editor: EditorCanvas
    private(set) var area: CGRect
    private var concealed = false
    private var export: Task<Void, Never>?
    private let bar: CaptureToolbar
    private let palette: CaptureToolbar
    private var moveObserver: NSObjectProtocol?
    func waitForRender() async { await export?.value }
    override var canBecomeKey: Bool { false }

    init(pin: PinPanel) {
        self.pin = pin
        editor = EditorCanvas(pin.shot, pin: true)
        area = editor.edits.visible
        let width = (pin.screen?.visibleFrame.width ?? 1000) - 20
        var perform: ((CaptureControl) -> Void)?
        bar = CaptureToolbar(maxWidth: width, pin: true) { perform?($0) }
        palette = CaptureToolbar(maxWidth: width, palette: true, pin: true) { perform?($0) }
        super.init(contentRect: CGRect(origin: .zero, size: bar.frame.size),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        perform = { [weak self] in self?.perform($0) }
        isReleasedWhenClosed = false
        isRestorable = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        animationBehavior = .none
        level = pin.level
        collectionBehavior = pin.collectionBehavior
        hidesOnDeactivate = false
        contentView?.addSubview(bar)
        contentView?.addSubview(palette)
    }

    func attach(tool: EditTool) {
        guard let view = pin.contentView else { return }
        editor.frame = view.bounds
        editor.autoresizingMask = [.width, .height]
        // Keep the pin's zoom feedback above the image while annotating.
        view.addSubview(editor, positioned: .below, relativeTo: nil)
        editor.select(tool)
        editor.onChange = { [weak self] in
            guard let self else { return }
            self.adjust(to: self.editor.edits.visible)
            self.layoutBar()
        }
        NSApp.activate()
        pin.makeKeyAndOrderFront(nil)
        pin.makeFirstResponder(editor)
        pin.addChildWindow(self, ordered: .above)
        moveObserver = NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: pin,
                                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.layoutBar() }
        }
        layoutBar()
    }

    func detach() {
        export?.cancel()
        export = nil
        if let moveObserver { NotificationCenter.default.removeObserver(moveObserver) }
        editor.onChange = nil
        editor.finishText(discard: true)
        editor.removeFromSuperview()
        pin.removeChildWindow(self)
        close()
    }

    // Keep the same screen pixels under the crop, even after dragging a cropped pin.
    private func adjust(to target: CGRect) {
        guard target != area else { return }
        pin.stopZooming()
        let frame = pin.frame
        let sx = frame.width / area.width, sy = frame.height / area.height
        var next = CGRect(x: frame.minX + (target.minX - area.minX) * sx,
                          y: frame.maxY - (target.maxY - area.minY) * sy,
                          width: max(1, target.width * sx), height: max(1, target.height * sy))
        // Undoing a crop after magnifying a detail can restore a huge image.
        let limit = pin.maximumScale(for: target.size)
        if max(sx, sy) > limit {
            next = PinGeometry.zoom(next, natural: target.size, scale: limit,
                                    anchor: CGPoint(x: frame.midX, y: frame.midY), maximumScale: limit)
        }
        area = target
        pin.setFrame(next, display: true)
    }

    func layoutBar() {
        guard !concealed && pin.isVisible else { orderOut(nil); return }
        let tool = editor.movingPin ? nil : editor.tool
        bar.update(tool: tool, editor: editor)
        palette.isHidden = tool?.usesInk != true
        if !palette.isHidden { palette.update(tool: tool, editor: editor) }
        let extra = palette.isHidden ? 0 : palette.frame.height + 6
        let size = CGSize(width: bar.frame.width, height: bar.frame.height + extra)
        let display = NSScreen.screens.first { $0.frame.contains(CGPoint(x: pin.frame.midX, y: pin.frame.midY)) }
            ?? NSScreen.screens.first { $0.frame.intersects(pin.frame) }
        let safe = (display?.visibleFrame ?? pin.frame.insetBy(dx: -600, dy: -400)).insetBy(dx: 8, dy: 8)
        let below = pin.frame.minY - safe.minY
        let above = safe.maxY - pin.frame.maxY
        let down = below >= bar.frame.height + palette.frame.height + 16 || below >= above
        let y = down ? pin.frame.minY - size.height - 9 : pin.frame.maxY + 9
        let target = CGRect(origin: CGPoint(x: (pin.frame.midX - size.width / 2).rounded(), y: y.rounded()),
                            size: size).contained(in: safe)
        if frame != target { setFrame(target, display: true) }
        bar.setFrameOrigin(CGPoint(x: 0, y: down ? extra : 0))
        palette.setFrameOrigin(CGPoint(x: 0, y: down ? 0 : bar.frame.height + 6))
        if !isVisible { orderFrontRegardless() }
    }

    func cancel() {
        if !editor.cancelCurrentInput() { perform(.finish(.cancel)) }
    }

    private func perform(_ control: CaptureControl) {
        if control == .finish(.cancel) {
            editor.finishText(discard: true)
            adjust(to: CGRect(origin: .zero, size: pin.shot.size))
            pin.finishEditing(nil)
            return
        }
        guard export == nil, !editor.isDrawing else { return }
        editor.finishText()
        pin.makeKeyAndOrderFront(nil)
        pin.makeFirstResponder(editor)
        switch control {
        case .move, .dragPin: editor.movingPin = true
        case .tool(let tool):
            editor.movingPin = false
            editor.select(tool)
        case .ink(let color): editor.color = color
        case .width(let width): editor.thickness = width
        case .undo, .redo: editor.step(redo: control == .redo)
        case .apply, .finish(.copy), .finish(.save): render(control); return
        case .finish: break
        }
        pin.invalidateCursorRects(for: editor)
        layoutBar()
    }

    private func render(_ control: CaptureControl) {
        let snapshot = editor.edits
        if control == .apply, !snapshot.canUndo { pin.finishEditing(nil); return }
        editor.exporting = true
        export = Task { [weak self] in
            let output = await Task.detached(priority: .userInitiated) { try snapshot.render() }.result
            guard let self, !Task.isCancelled else { return }
            self.export = nil
            self.editor.exporting = false
            do {
                let result = try output.get().identified(by: snapshot.source.id)
                if control == .apply { self.pin.finishEditing(result) }
                else if control == .finish(.copy) { ImageActions.copy(result) }
                else { ImageActions.save(result) }
            } catch { ImageActions.showError(error) }
        }
    }

    func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if flags == [.shift, .command], key == "z" { perform(.redo); return true }
        if flags == .command {
            switch key {
            case "z": perform(.undo)
            case "c": perform(.finish(.copy))
            case "s": perform(.finish(.save))
            case "e", "t": perform(.apply)
            case "w": cancel()
            default: return false
            }
            return true
        }
        guard flags.isEmpty, !editor.isTyping else { return false }
        switch Int(event.keyCode) {
        case kVK_Escape: cancel()
        case kVK_Return, kVK_ANSI_KeypadEnter: perform(.apply)
        case kVK_Tab: concealed.toggle(); layoutBar()
        case kVK_ANSI_V: perform(.dragPin)
        default:
            guard let tool = EditTool.matching(key) else { return false }
            perform(.tool(tool))
        }
        return true
    }
}
