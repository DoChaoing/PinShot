import AppKit

@MainActor
package final class PinCollection {
    package private(set) var panels: [PinPanel] = []
    package private(set) var hidden = false
    var onEdit: ((PinPanel) -> Void)?

    package init() {}

    package func add(_ shot: Shot, frame: CGRect) {
        // A new pin must not expose other images the user deliberately hid.
        let panel = PinPanel(shot: shot, frame: frame)
        panel.onEdit = onEdit
        panel.onClose = { [weak self] closed in
            self?.panels.removeAll { $0 === closed }
        }
        panels.append(panel)
        panel.orderFrontRegardless()
    }

    package func toggle() {
        guard !panels.isEmpty else { return }
        hidden.toggle()
        for panel in panels {
            if hidden { panel.orderOut(nil) } else { panel.orderFrontRegardless() }
        }
    }

    package func closeAll() {
        for panel in panels { panel.close() }
        hidden = false
    }

    func recoverOffscreenPins() {
        guard let screen = NSScreen.atPointer else { return }
        for panel in panels where !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(panel.frame) }) {
            let frame = PinGeometry.fitted(panel.frame.size, near: NSEvent.mouseLocation, in: screen.visibleFrame)
            panel.setFrame(frame, display: true)
        }
    }
}

@MainActor
package final class PinPanel: NSPanel {
    package override var canBecomeKey: Bool { true }
    package private(set) var shot: Shot
    private let canvas: PinView
    private var refreshLink: CADisplayLink?
    private var pendingZoom: (factor: CGFloat, anchor: CGPoint)?
    var onClose: ((PinPanel) -> Void)?
    var onEdit: ((PinPanel) -> Void)?
    package var scale: CGFloat { frame.width / shot.size.width }

    package init(shot: Shot, frame: CGRect) {
        self.shot = shot
        canvas = PinView(shot: shot)
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isRestorable = false
        animationBehavior = .none
        level = .floating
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
        super.close()
        onClose?(self)
        onClose = nil
    }

    package override func orderOut(_ sender: Any?) {
        stopZooming()
        super.orderOut(sender)
    }

    private func stopZooming() {
        refreshLink?.invalidate()
        refreshLink = nil
        pendingZoom = nil
    }

    // The first tick responds immediately. During a burst, consume all accumulated
    // input at the display's cadence, then disconnect on the first idle frame.
    package func queueZoom(by factor: CGFloat, anchor: CGPoint) {
        guard factor.isFinite, factor > 0, factor != 1 else { return }
        if refreshLink == nil {
            zoom(to: scale * factor, anchor: anchor)
            let link = canvas.displayLink(target: self, selector: #selector(displayTick(_:)))
            if let fps = screen?.maximumFramesPerSecond, fps > 60, !ProcessInfo.processInfo.isLowPowerModeEnabled {
                let peak = Float(min(120, fps))
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: peak, preferred: peak)
            }
            link.add(to: .main, forMode: .common)
            refreshLink = link
        } else {
            pendingZoom = ((pendingZoom?.factor ?? 1) * factor, anchor)
        }
    }

    @objc private func displayTick(_ sender: CADisplayLink) { flushZoom() }

    package func flushZoom() {
        guard let next = pendingZoom else { stopZooming(); return }
        pendingZoom = nil
        zoom(to: scale * next.factor, anchor: next.anchor)
    }

    package func zoom(to scale: CGFloat, anchor: CGPoint? = nil) {
        let center = CGPoint(x: frame.midX, y: frame.midY)
        // Bound the backing store even for very large images pasted from other applications.
        let display = screen?.frame.size ?? CGSize(width: 2560, height: 1600)
        let limit = min(display.width * 1.5 / shot.size.width, display.height * 1.5 / shot.size.height)
        let target = PinGeometry.zoom(frame, natural: shot.size, scale: min(scale, limit), anchor: anchor ?? center)
        if target != frame { setFrame(target, display: false) }
        canvas.flash("\(Int((self.scale * 100).rounded()))%", symbol: "arrow.up.left.and.arrow.down.right")
    }

    package func setOpacity(_ value: CGFloat) {
        let target = min(1, max(0.2, value))
        if target != alphaValue { alphaValue = target }
        canvas.flash("不透明度 \(Int((alphaValue * 100).rounded()))%", symbol: "circle.lefthalf.filled")
    }

    package func replace(with result: Shot, visible: CGRect) {
        stopZooming()
        let sx = frame.width / shot.size.width, sy = frame.height / shot.size.height
        let target = CGRect(x: frame.minX + visible.minX * sx, y: frame.maxY - visible.maxY * sy,
                            width: max(1, visible.width * sx), height: max(1, visible.height * sy))
        shot = result
        canvas.replaceImage(result.image)
        setFrame(target, display: true)
    }

    @objc private func chooseOpacity(_ item: NSMenuItem) { setOpacity(CGFloat(item.tag) / 100) }
    @objc private func originalSize() { stopZooming(); zoom(to: 1) }
    @objc private func zoomIn() { stopZooming(); zoom(to: scale * 1.2) }
    @objc private func zoomOut() { stopZooming(); zoom(to: scale / 1.2) }
    @objc private func copyShot() { ImageActions.copy(shot) }
    @objc private func editShot() { onEdit?(self) }
    @objc private func saveShot() { ImageActions.save(shot) }
    @objc private func closeShot() { close() }

    func contextMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ selector: Selector, _ key: String, _ icon: String) {
            let item = menu.addItem(withTitle: title, action: selector, keyEquivalent: key)
            item.target = self
            item.image = NSImage(systemSymbolName: icon, accessibilityDescription: title)
        }
        add("复制图片", #selector(copyShot), "c", "doc.on.doc")
        add("编辑图片…", #selector(editShot), "e", "square.and.pencil")
        add("保存为 PNG…", #selector(saveShot), "s", "square.and.arrow.down")
        menu.addItem(.separator())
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
        if flags == .command || (flags == [.command, .shift] && event.charactersIgnoringModifiers == "+") {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "c": copyShot()
            case "e": editShot()
            case "s": saveShot()
            case "w": close()
            case "0": originalSize()
            case "=", "+": zoomIn()
            case "-": zoomOut()
            default: return super.performKeyEquivalent(with: event)
            }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    package override func cancelOperation(_ sender: Any?) { close() }
}

@MainActor
private final class PinView: NSView {
    private var panel: PinPanel? { window as? PinPanel }
    private var image: CGImage
    private let badge = Badge()
    private var dismiss: Timer?
    override var acceptsFirstResponder: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.contents = image }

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
        setAccessibilityLabel("贴图，右键查看更多操作")
    }

    required init?(coder: NSCoder) { nil }

    func replaceImage(_ image: CGImage) {
        self.image = image
        layer?.contents = image
        badge.isHidden = true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func menu(for event: NSEvent) -> NSMenu? { panel?.contextMenu() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            panel?.close()
        } else {
            panel?.makeKeyAndOrderFront(nil)
            panel?.performDrag(with: event)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard let panel, event.scrollingDeltaY != 0, event.momentumPhase.isEmpty else { return }
        let step = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.006 : 0.09)
        if event.modifierFlags.contains(.option) {
            panel.setOpacity(panel.alphaValue + step)
        } else {
            panel.queueZoom(by: exp(max(-0.5, min(0.5, step))),
                            anchor: panel.convertPoint(toScreen: event.locationInWindow))
        }
    }

    override func magnify(with event: NSEvent) {
        guard let panel else { return }
        panel.queueZoom(by: 1 + event.magnification,
                        anchor: panel.convertPoint(toScreen: event.locationInWindow))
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
