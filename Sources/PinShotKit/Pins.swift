import AppKit

@MainActor
package final class PinCollection {
    package static let alwaysOnTopKey = "pins.alwaysOnTop"
    private let preferences: UserDefaults
    package private(set) var panels: [PinPanel] = []
    package private(set) var hidden = false
    var visibleNormalPanels: [PinPanel] { panels.filter { $0.isVisible && $0.level == .normal } }
    var onEdit: ((PinPanel) -> Void)?
    var onChange: ((Shot) -> Void)?

    package init(preferences: UserDefaults = .standard) {
        self.preferences = preferences
    }

    private func placement(_ frame: CGRect, for shot: Shot, in bounds: CGRect) -> CGRect {
        let copies = panels.compactMap { panel -> CGRect? in
            guard panel.shot.id == shot.id, panel.frame.intersects(bounds) else { return nil }
            return panel.frame.intersection(bounds)
        }
        return PinGeometry.staggered(frame, avoiding: copies, in: bounds)
    }

    @discardableResult package func add(_ shot: Shot, near point: CGPoint, in bounds: CGRect) -> PinPanel {
        let frame = PinGeometry.fitted(shot.size, near: point, in: bounds)
        return add(shot, frame: frame, in: bounds)
    }

    @discardableResult package func add(_ shot: Shot, frame: CGRect, in bounds: CGRect? = nil) -> PinPanel {
        // Read once per new window. Existing pins keep their individual levels.
        let alwaysOnTop = preferences.object(forKey: Self.alwaysOnTopKey) as? Bool ?? true
        let target = bounds.map { placement(frame, for: shot, in: $0) } ?? frame
        let panel = PinPanel(shot: shot, frame: target, alwaysOnTop: alwaysOnTop)
        panel.onEdit = onEdit
        panel.onChange = onChange
        panel.onClose = { [weak self] closed in
            self?.panels.removeAll { $0 === closed }
        }
        panels.append(panel)
        panel.orderFrontRegardless()
        // A new pin is ready for direct editing with tool keys, ⌘E and ⌘C without
        // requiring a preliminary click. Nonactivating panels can be key alone.
        panel.makeKeyAndOrderFront(nil)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let animation = CABasicAnimation(keyPath: "opacity")
            animation.fromValue = 0.4
            animation.toValue = 1
            animation.duration = 0.11
            panel.contentView?.layer?.add(animation, forKey: "pin")
        }
        return panel
    }

    package func toggle() {
        guard !panels.isEmpty else { return }
        hidden.toggle()
        for panel in panels {
            if hidden { panel.orderOut(nil) } else { panel.orderFrontRegardless(); panel.restoreTools() }
        }
    }

    func bringForward() {
        let visible = visibleNormalPanels
        // Raise the backmost pin first to preserve overlaps. Only query our own windows.
        let byNumber = Dictionary(uniqueKeysWithValues: visible.map { ($0.windowNumber, $0) })
        let ordered = NSWindow.windowNumbers(options: [])?.reversed().compactMap { byNumber[$0.intValue] }
        for panel in ordered ?? visible { panel.orderFrontRegardless() }
    }

    package func closeAll() {
        for panel in panels { panel.close() }
        hidden = false
    }

    func recoverOffscreenPins() {
        guard let screen = NSScreen.atPointer else { return }
        for panel in panels where !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(panel.frame) }) {
            let frame = PinGeometry.fitted(panel.frame.size, near: NSEvent.mouseLocation, in: screen.visibleFrame)
            panel.setFrame(placement(frame, for: panel.shot, in: screen.visibleFrame), display: true)
        }
    }
}

@MainActor
package final class PinPanel: NSPanel {
    package override var canBecomeKey: Bool { true }
    package private(set) var shot: Shot
    private let canvas: PinView
    private var refreshLink: CADisplayLink?
    private var pendingZoom: CGRect?
    private var preciseFrame: CGRect?
    var onClose: ((PinPanel) -> Void)?
    var onEdit: ((PinPanel) -> Void)?
    var onChange: ((Shot) -> Void)?
    weak var editorWindow: EditorWindow?
    private var editing: PinTools?
    package var editor: EditorCanvas? { editing?.editor }
    package var toolsView: NSView? { editing?.contentView }
    package func waitForRender() async { await editing?.waitForRender() }
    private var naturalSize: CGSize { editing?.area.size ?? shot.size }
    private var canZoom: Bool {
        guard let editor else { return true }
        return !editor.isDrawing && !editor.isTyping && !editor.exporting
    }
    package var scale: CGFloat { scale(of: zoomFrame) }

    package init(shot: Shot, frame: CGRect, alwaysOnTop: Bool = true) {
        self.shot = shot
        canvas = PinView(shot: shot)
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isRestorable = false
        animationBehavior = .none
        level = alwaysOnTop ? .floating : .normal
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        contentView = canvas
        setFrame(frame, display: false)
        makeFirstResponder(canvas)
    }

    package override func close() {
        stopZooming()
        editing?.detach()
        editing = nil
        super.close()
        onClose?(self)
        onClose = nil
    }

    package override func orderOut(_ sender: Any?) {
        stopZooming()
        editing?.orderOut(nil)
        super.orderOut(sender)
    }

    func stopZooming() {
        refreshLink?.invalidate()
        refreshLink = nil
        pendingZoom = nil
    }

    // AppKit rounds window sizes up to whole points. Keep fractional input
    // across frames, but use the real window again after a drag or a crop.
    private func windowFrame(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX.rounded(), y: rect.minY.rounded(),
               width: rect.width.rounded(), height: rect.height.rounded())
    }

    private var zoomFrame: CGRect {
        if let preciseFrame, windowFrame(preciseFrame) == frame { return preciseFrame }
        return frame
    }

    private func scale(of rect: CGRect) -> CGFloat {
        let size = naturalSize
        return size.width >= size.height ? rect.width / size.width : rect.height / size.height
    }

    func maximumScale(for size: CGSize) -> CGFloat {
        let display = screen?.frame.size ?? CGSize(width: 2560, height: 1600)
        return min(8, display.width * 1.5 / size.width, display.height * 1.5 / size.height)
    }

    private func zoomTarget(from rect: CGRect, scale: CGFloat, anchor: CGPoint) -> CGRect {
        PinGeometry.zoom(rect, natural: naturalSize, scale: scale, anchor: anchor,
                         maximumScale: maximumScale(for: naturalSize))
    }

    // The first tick responds immediately. During a burst, consume all accumulated
    // input at the display's cadence, then disconnect on the first idle frame.
    package func queueZoom(by factor: CGFloat, anchor: CGPoint) {
        guard canZoom, factor.isFinite, factor > 0, factor != 1 else { return }
        let base = pendingZoom ?? zoomFrame
        let target = zoomTarget(from: base, scale: scale(of: base) * factor, anchor: anchor)
        if refreshLink == nil {
            applyZoom(target)
            let link = canvas.displayLink(target: self, selector: #selector(displayTick(_:)))
            if let fps = screen?.maximumFramesPerSecond, fps > 60, !ProcessInfo.processInfo.isLowPowerModeEnabled {
                let peak = Float(min(120, fps))
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: peak, preferred: peak)
            }
            link.add(to: .main, forMode: .common)
            refreshLink = link
        } else {
            pendingZoom = target
        }
    }

    @objc private func displayTick(_ sender: CADisplayLink) { flushZoom() }

    package func flushZoom() {
        guard canZoom, let next = pendingZoom else { stopZooming(); return }
        pendingZoom = nil
        applyZoom(next)
    }

    package func zoom(to scale: CGFloat, anchor: CGPoint? = nil) {
        guard canZoom, scale.isFinite else { return }
        stopZooming()
        let base = zoomFrame
        let center = CGPoint(x: base.midX, y: base.midY)
        applyZoom(zoomTarget(from: base, scale: scale, anchor: anchor ?? center))
    }

    private func applyZoom(_ target: CGRect) {
        preciseFrame = target
        let next = windowFrame(target)
        if next != frame {
            setFrame(next, display: false)
            editor?.needsDisplay = true
            editing?.layoutBar()
        }
        let ratio = scale(of: target)
        let percent = Int((ratio * 100).rounded())
        let minimum = PinGeometry.minimumScale(for: naturalSize)
        let label = ratio <= minimum + 0.000001 ? "已到最小" : "\(percent)%"
        canvas.flash(label, symbol: "arrow.up.left.and.arrow.down.right")
    }

    package func setOpacity(_ value: CGFloat) {
        let target = min(1, max(0.2, value))
        if target != alphaValue { alphaValue = target }
        canvas.flash("不透明度 \(Int((alphaValue * 100).rounded()))%", symbol: "circle.lefthalf.filled")
    }

    package func replace(with result: Shot, visible: CGRect) {
        guard editing == nil else { return }
        stopZooming()
        let sx = frame.width / shot.size.width, sy = frame.height / shot.size.height
        let target = CGRect(x: frame.minX + visible.minX * sx, y: frame.maxY - visible.maxY * sy,
                            width: max(1, visible.width * sx), height: max(1, visible.height * sy))
        shot = result.identified(by: shot.id)
        canvas.replaceImage(result.image)
        setFrame(target, display: true)
        onChange?(shot)
    }

    package func beginEditing(_ tool: EditTool? = nil) {
        guard editing == nil else { return }
        // A second edit session could overwrite the first session's changes.
        if let editorWindow {
            editorWindow.present(selecting: tool)
            return
        }
        stopZooming()
        canvas.hideControls(animated: false)
        let tools = PinTools(pin: self)
        editing = tools
        canvas.layer?.contents = nil
        tools.attach(tool: tool ?? .arrow)
    }

    func finishEditing(_ result: Shot?) {
        guard let editing else { return }
        stopZooming()
        editing.detach()
        self.editing = nil
        if let result { shot = result.identified(by: shot.id) }
        canvas.replaceImage(shot.image)
        makeFirstResponder(canvas)
        if result != nil { onChange?(shot) }
    }

    func restoreTools() { editing?.layoutBar() }

    @objc private func toggleAlwaysOnTop() {
        let enabled = level != .floating
        level = enabled ? .floating : .normal
        editing?.level = level
        // Keep the pin in view until another window is brought forward.
        if isVisible { orderFrontRegardless() }
        canvas.flash(enabled ? "已置顶" : "已取消置顶", symbol: enabled ? "pin.fill" : "pin.slash")
    }

    @objc private func chooseOpacity(_ item: NSMenuItem) { setOpacity(CGFloat(item.tag) / 100) }
    @objc private func originalSize() { zoom(to: 1) }
    @objc private func zoomIn() { zoom(to: scale * 1.2) }
    @objc private func zoomOut() { zoom(to: scale / 1.2) }
    @objc func copyShot() { ImageActions.copy(shot) }
    @objc func editShot() { beginEditing() }
    @objc private func openEditor() { onEdit?(self) }
    @objc private func saveShot() { ImageActions.save(shot) }
    @objc func closeShot() { close() }

    func contextMenu() -> NSMenu {
        let menu = NSMenu()
        @discardableResult func add(_ title: String, _ selector: Selector, _ key: String, _ icon: String) -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: selector, keyEquivalent: key)
            item.target = self
            item.image = NSImage(systemSymbolName: icon, accessibilityDescription: title)
            return item
        }
        add("复制图片", #selector(copyShot), "c", "doc.on.doc")
        if editorWindow != nil {
            add("继续在独立窗口编辑", #selector(editShot), "e", "arrow.up.forward.app")
        } else {
            add("原位标注", #selector(editShot), "e", "pencil.tip")
            add("在独立窗口编辑…", #selector(openEditor), "", "arrow.up.forward.app")
        }
        add("保存为 PNG…", #selector(saveShot), "s", "square.and.arrow.down")
        menu.addItem(.separator())
        add("始终置顶", #selector(toggleAlwaysOnTop), "", "pin").state = level == .floating ? .on : .off
        add("放大", #selector(zoomIn), "=", "plus.magnifyingglass")
        add("缩小", #selector(zoomOut), "-", "minus.magnifyingglass")
        add("原始大小", #selector(originalSize), "0", "1.magnifyingglass")
        let opacity = menu.addItem(withTitle: "不透明度  \(Int((alphaValue * 100).rounded()))%",
                                   action: nil, keyEquivalent: "")
        opacity.image = NSImage(systemSymbolName: "circle.lefthalf.filled", accessibilityDescription: "不透明度")
        let options = NSMenu()
        for value in stride(from: 100, through: 20, by: -10) {
            let item = options.addItem(withTitle: "\(value)%", action: #selector(chooseOpacity(_:)), keyEquivalent: "")
            item.target = self
            item.tag = value
            item.state = Int((alphaValue * 100).rounded()) == value ? .on : .off
        }
        opacity.submenu = options
        menu.addItem(.separator())
        add("关闭贴图", #selector(closeShot), "w", "xmark")
        return menu
    }

    package override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if event.isARepeat, !(firstResponder is NSTextView),
           (flags == .command && (key == "e" || key == "w")) || (flags.isEmpty && key == "\u{1b}") {
            return true
        }
        if canZoom, flags == .command || (flags == [.command, .shift] && (key == "+" || key == "=")) {
            switch key {
            case "0": originalSize(); return true
            case "=", "+": zoomIn(); return true
            case "-": zoomOut(); return true
            default: break
            }
        }
        if let editing {
            if let field = firstResponder as? NSTextView {
                if field.handleEditingShortcut(event) { return true }
                if !event.modifierFlags.contains(.command) { return super.performKeyEquivalent(with: event) }
            }
            return editing.handle(event) || super.performKeyEquivalent(with: event)
        }
        if flags.isEmpty, !event.isARepeat, let tool = EditTool.matching(key, editing: false) {
            beginEditing(tool)
            return true
        }
        if flags == .command {
            switch key {
            case "c": copyShot()
            case "e": editShot()
            case "s": saveShot()
            case "w": close()
            default: return super.performKeyEquivalent(with: event)
            }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    package override func sendEvent(_ event: NSEvent) {
        // Handle gestures once for the whole pin, including hover buttons and
        // the annotation canvas, without activating the app or a global monitor.
        if event.type == .scrollWheel || event.type == .magnify, canZoom {
            handleZoomGesture(event)
            return
        }
        if event.type == .leftMouseDown { stopZooming() }
        if event.type == .keyDown, !(firstResponder is NSTextView), performKeyEquivalent(with: event) { return }
        super.sendEvent(event)
    }

    fileprivate func handleZoomGesture(_ event: NSEvent) {
        guard canZoom else { return }
        if event.phase.contains(.cancelled) { stopZooming(); return }
        defer {
            if event.phase.contains(.ended) {
                flushZoom()
                stopZooming()
            }
        }
        let point = event.locationInWindow
        let anchor = (event.window?.convertPoint(toScreen: point) ?? point).clamped(to: frame)
        if event.type == .magnify {
            queueZoom(by: 1 + event.magnification, anchor: anchor)
            return
        }
        guard event.momentumPhase.isEmpty else { return }
        let precise = event.hasPreciseScrollingDeltas
        // Some smooth wheels only report a fractional line delta before
        // accumulating their first whole point.
        let fractional = precise && event.scrollingDeltaY == 0 && !event.phase.contains(.ended)
        let dy = fractional ? event.deltaY : event.scrollingDeltaY
        let dx = fractional ? event.deltaX : event.scrollingDeltaX
        guard dy.isFinite, dy != 0, abs(dy) >= abs(dx) else { return }
        let step = dy * (precise && !fractional ? 0.006 : 0.09)
        if event.modifierFlags.contains(.option) {
            setOpacity(alphaValue + step)
            return
        }
        let direction = event.isDirectionInvertedFromDevice ? -step : step
        let factor = exp(max(-0.5, min(0.5, direction)))
        if precise {
            queueZoom(by: factor, anchor: anchor)
        } else {
            zoom(to: scale * factor, anchor: anchor)
        }
    }

    package override func cancelOperation(_ sender: Any?) {
        if let editing { editing.cancel() } else { close() }
    }
}

@MainActor
private final class PinView: NSView {
    private var panel: PinPanel? { window as? PinPanel }
    private var image: CGImage
    private let badge = Badge()
    private var dismiss: Timer?
    private var controlsGeneration = 0
    override var acceptsFirstResponder: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.contents = panel?.editor == nil ? image : nil }
    private let controls = NSView(frame: NSRect(x: 0, y: 0, width: 96, height: 34))

    init(shot: Shot) {
        self.image = shot.image
        super.init(frame: CGRect(origin: .zero, size: shot.size))
        wantsLayer = true
        layerContentsPlacement = .scaleAxesIndependently
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.contents = image
        layer?.minificationFilter = .linear
        badge.isHidden = true
        addSubview(badge)
        controls.wantsLayer = true
        controls.layer?.cornerRadius = 11
        controls.layer?.backgroundColor = Ink.background.cgColor
        controls.layer?.borderWidth = 0.8
        controls.layer?.borderColor = Ink.edge.cgColor
        controls.isHidden = true
        addSubview(controls)
        for (i, spec) in [("pencil.tip", "编辑贴图  ⌘E", #selector(PinPanel.editShot)),
                          ("doc.on.doc", "复制  ⌘C", #selector(PinPanel.copyShot)),
                          ("xmark", "关闭贴图  ⌘W", #selector(PinPanel.closeShot))].enumerated() {
            let button = NSButton(image: Ink.symbol(spec.0, size: 14, color: i == 0 ? Ink.cyan : .white)!,
                                  target: nil, action: spec.2)
            button.isBordered = false
            button.frame = CGRect(x: 3 + i * 30, y: 2, width: 30, height: 30)
            button.toolTip = spec.1
            button.setAccessibilityLabel(spec.1)
            controls.addSubview(button)
        }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
        setAccessibilityLabel("贴图，滚动或捏合缩放，⌘0 恢复原始大小，⌘E 原位标注，右键查看更多操作")
    }

    required init?(coder: NSCoder) { nil }

    func replaceImage(_ image: CGImage) {
        self.image = image
        layer?.contents = image
        badge.isHidden = true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func menu(for event: NSEvent) -> NSMenu? { panel?.editor == nil ? panel?.contextMenu() : nil }
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
        if !controls.isHidden { addCursorRect(controls.frame, cursor: .arrow) }
    }

    override func layout() {
        super.layout()
        controls.setFrameOrigin(CGPoint(x: bounds.maxX - 104, y: bounds.maxY - 42))
        if bounds.width < 112 || bounds.height < 52 {
            controlsGeneration += 1
            controls.isHidden = true
            controls.alphaValue = 1
        }
    }

    override func mouseEntered(with event: NSEvent) { revealControls() }
    override func mouseExited(with event: NSEvent) { hideControls() }
    func hideControls(animated: Bool = true) {
        controlsGeneration += 1
        let generation = controlsGeneration
        badge.isHidden = true
        window?.invalidateCursorRects(for: self)
        guard !controls.isHidden else { return }
        if !animated || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            controls.isHidden = true
            controls.alphaValue = 1
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.12
            controls.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.controlsGeneration == generation else { return }
                self.controls.isHidden = true
                self.controls.alphaValue = 1
            }
        })
    }

    private func revealControls() {
        guard panel?.editor == nil, bounds.width >= 112, bounds.height >= 52 else { return }
        for case let button as NSButton in controls.subviews { button.target = panel }
        controlsGeneration += 1
        controls.isHidden = false
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            controls.alphaValue = 1
        } else {
            controls.alphaValue = 0
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                controls.animator().alphaValue = 1
            }
        }
        window?.invalidateCursorRects(for: self)
    }
    override func smartMagnify(with event: NSEvent) { panel?.beginEditing() }

    // AppKit can also deliver a gesture directly through the responder chain.
    override func scrollWheel(with event: NSEvent) { panel?.handleZoomGesture(event) }
    override func magnify(with event: NSEvent) { panel?.handleZoomGesture(event) }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 && panel?.editor == nil {
            panel?.close()
        } else {
            panel?.makeKeyAndOrderFront(nil)
            panel?.performDrag(with: event)
            panel?.restoreTools()
        }
    }

    func flash(_ text: String, symbol: String) {
        badge.set(text, symbol: symbol)
        badge.isHidden = bounds.width < badge.frame.width + 12 || bounds.height < 48
        guard !badge.isHidden else { return }
        badge.setFrameOrigin(CGPoint(x: ((bounds.width - badge.frame.width) / 2).rounded(), y: 10))
        if let dismiss {
            dismiss.fireDate = Date(timeIntervalSinceNow: 0.7)
        } else {
            let timer = Timer(timeInterval: 0.7, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.badge.isHidden = true
                    self?.dismiss = nil
                }
            }
            dismiss = timer
            RunLoop.main.add(timer, forMode: .common)
        }
    }
}
