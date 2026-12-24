import AppKit
import Carbon.HIToolbox

@MainActor
package final class CaptureView: NSView {
    private let image: CGImage
    private let geometry: CaptureGeometry
    private var selection: Selection
    private var onAction: ((CaptureAction, CGRect?) -> Void)?
    private let shades = (0..<4).map { _ in CALayer() }
    private let border = CALayer()
    private let dots = Selection.Handle.allCases.map { _ in CALayer() }
    private let badge = Badge()
    private lazy var toolbar = CaptureToolbar { [weak self] in self?.finish($0) }

    package override var isFlipped: Bool { true }
    package override var acceptsFirstResponder: Bool { true }
    package override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    package override var wantsUpdateLayer: Bool { true }
    package override func updateLayer() { layer?.contents = image }

    init(shot: Shot, screenFrame: CGRect, onAction: @escaping (CaptureAction, CGRect?) -> Void) {
        image = shot.image
        geometry = CaptureGeometry(screen: screenFrame, pixels: CGSize(width: image.width, height: image.height))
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
        addSubview(toolbar)
        addSubview(badge)
        refresh()
    }

    required init?(coder: NSCoder) { nil }

    func finish(_ action: CaptureAction) {
        guard action == .cancel || (selection.rect != nil && !selection.isDragging) else { return }
        let callback = onAction
        onAction = nil
        callback?(action, action == .cancel ? nil : selection.rect)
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
        let handles = completed && rect.width >= 16 && rect.height >= 16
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
            badge.set("拖动框选   ·   Esc 取消", symbol: "viewfinder")
            positionBadge(x: bounds.midX - badge.frame.width / 2, y: 52)
        }
        if completed { positionToolbar(below: rect) }
        let hideToolbar = !completed
        if toolbar.isHidden != hideToolbar { toolbar.isHidden = hideToolbar }
        if !selection.isDragging { window?.invalidateCursorRects(for: self) }
    }

    private func positionBadge(x: CGFloat, y: CGFloat) {
        let rect = CGRect(x: x.rounded(), y: y.rounded(), width: badge.frame.width, height: badge.frame.height)
        let origin = rect.contained(in: bounds.insetBy(dx: 8, dy: 8)).origin
        if badge.frame.origin != origin { badge.setFrameOrigin(origin) }
    }

    private func positionToolbar(below rect: CGRect) {
        let size = toolbar.frame.size
        var y = rect.maxY + 12
        if y + size.height + 8 > bounds.maxY {
            y = rect.minY - size.height - 12
            if y < 8 { y = rect.maxY - size.height - 14 }
        }
        let position = CGPoint(x: (rect.maxX - size.width).rounded(), y: y.rounded())
        toolbar.frame = CGRect(origin: position, size: size).contained(in: bounds.insetBy(dx: 8, dy: 8))
        if toolbar.frame.insetBy(dx: -6, dy: -6).intersects(badge.frame) {
            let newY = toolbar.frame.minY >= 46 ? toolbar.frame.minY - 38 : rect.minY + 10
            positionBadge(x: rect.minX, y: newY)
        }
    }

    package override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
        if let rect = selection.rect {
            addCursorRect(rect, cursor: .openHand)
            for handle in Selection.Handle.allCases {
                let p = handle.point(in: rect)
                let hit = CGRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12)
                addCursorRect(hit, cursor: handle.axes.x == 0 ? .resizeUpDown :
                              handle.axes.y == 0 ? .resizeLeftRight : .crosshair)
            }
        }
        if !toolbar.isHidden { addCursorRect(toolbar.frame, cursor: .arrow) }
    }

    package override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if event.clickCount == 2, selection.rect?.contains(point) == true {
            finish(.copy)
            return
        }
        selection.begin(point)
        refresh()
    }

    package override func mouseDragged(with event: NSEvent) {
        let previous = selection.rect
        selection.update(convert(event.locationInWindow, from: nil))
        if previous != selection.rect { refresh() }
    }

    package override func mouseUp(with event: NSEvent) {
        selection.end(convert(event.locationInWindow, from: nil))
        refresh()
    }

    package override func rightMouseDown(with event: NSEvent) { finish(.cancel) }

    package override func keyDown(with event: NSEvent) {
        if !handle(event) { super.keyDown(with: event) }
    }

    func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let code = Int(event.keyCode)
        switch code {
        case kVK_Escape: finish(.cancel)
        case kVK_Return, kVK_ANSI_KeypadEnter: finish(.copy)
        case kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow:
            guard flags.isEmpty || flags == .shift else { return false }
            let step: CGFloat = flags == .shift ? 10 : 1
            let dx: CGFloat = code == kVK_LeftArrow ? -step : code == kVK_RightArrow ? step : 0
            let dy: CGFloat = code == kVK_UpArrow ? -step : code == kVK_DownArrow ? step : 0
            selection.nudge(dx: dx * bounds.width / CGFloat(image.width),
                            dy: dy * bounds.height / CGFloat(image.height))
            refresh()
        default:
            guard flags == .command else { return false }
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "t": finish(.pin)
            case "e": finish(.edit)
            case "c": finish(.copy)
            case "s": finish(.save)
            default: return false
            }
        }
        return true
    }
}
